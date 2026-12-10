# frozen_string_literal: true

# Chrome 158 rejects the wildcard origin Capybara 3.40 passes to
# Storage.clearDataForOrigin when it resets a session, which fails every system
# spec. Clear cookies browser-wide and storage for the origins specs visit.
module ChromeStorageReset
  def execute_cdp(cmd, params = {})
    return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    super("Network.clearBrowserCookies")
    storage_types = params[:storageTypes].split(",") - ["cookies"]
    return if storage_types.empty?

    port = Capybara.current_session.server&.port
    ["http://lvh.me", "http://localhost", "http://127.0.0.1"].each do |host|
      super("Storage.clearDataForOrigin", origin: [host, port].compact.join(":"), storageTypes: storage_types.join(","))
    end
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeStorageReset)
