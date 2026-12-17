require "test_helper"

# Chrome 158 rejects the "*" origin that Capybara 3.40.0's ChromeDriver#reset!
# passes to Storage.clearDataForOrigin, so every system test errors in its
# teardown. Mirrors the fix merged upstream (teamcapybara/capybara#2868): on
# that error, clear every cookie, then the local storage of the page that was
# open before the reset. Drop this once a Capybara release ships the fix.
module ChromeResetWithoutWildcardOrigin
  def reset!
    @origin_before_reset = origin_before_reset if @browser
    super
  ensure
    @origin_before_reset = nil
  end

  private
    def execute_cdp(cmd, params = {})
      super
    rescue Selenium::WebDriver::Error::InvalidArgumentError
      raise unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

      super("Network.clearBrowserCookies")
      return unless @origin_before_reset && params[:storageTypes].to_s.split(",").include?("local_storage")

      super("Storage.clearDataForOrigin", origin: @origin_before_reset, storageTypes: "local_storage")
    end

    def origin_before_reset
      origin = Addressable::URI.parse(current_url)&.origin
      origin if origin&.start_with?("http")
    rescue Selenium::WebDriver::Error::WebDriverError
      nil
    end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeResetWithoutWildcardOrigin) if Capybara::VERSION == "3.40.0"

# Browser tests for behaviour that only exists in JavaScript: the Stimulus
# controllers and the custom live-update stream actions (headless Chrome).
#
# Interactions go through the DOM (`press`, `press_key`, `type_into`:
# element.click(), dispatched keyboard events, value + input event) rather
# than WebDriver input, which headless Chrome intermittently stops delivering
# on some hosts. The page's own JavaScript handles them as it handles a user's.
class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driven_by :selenium, using: :headless_chrome, screen_size: [ 1440, 900 ]

  # Signs in through the real form, so the session cookie is the browser's.
  def sign_in(user = users(:alex), password: "password")
    visit new_session_path
    type_into find_field("email_address"), user.email_address
    type_into find_field("password"), password
    press find_button("Sign in")
    assert_no_current_path new_session_path
  end

  # Visits a page and waits until Stimulus has connected every controller on it.
  def visit_connected(path)
    visit path
    Timeout.timeout(Capybara.default_max_wait_time) { sleep 0.05 until stimulus_connected? }
  end

  # Each runs inside the element's synchronize, so an element that a live
  # update re-rendered between find and the script is found again and the
  # script retried, as Capybara's own node actions do.
  def press(element)
    element.synchronize { page.execute_script("arguments[0].click()", element) }
  end

  def press_key(element, key)
    element.synchronize do
      page.execute_script("arguments[0].dispatchEvent(new KeyboardEvent('keydown', { key: arguments[1], bubbles: true }))",
                          element, key)
    end
  end

  def type_into(field, text)
    field.synchronize do
      page.execute_script("arguments[0].value = arguments[1]; arguments[0].dispatchEvent(new Event('input', { bubbles: true }))",
                          field, text)
    end
  end

  private
    def stimulus_connected?
      page.evaluate_script(<<~JS)
        !!window.Stimulus && [...document.querySelectorAll("[data-controller]")].every((element) =>
          element.dataset.controller.split(/\\s+/).every((name) => window.Stimulus.getControllerForElementAndIdentifier(element, name)))
      JS
    end
end
