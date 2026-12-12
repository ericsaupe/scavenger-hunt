# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Party chat" do
  let(:hunt) { create(:hunt) }
  let!(:team) { create(:team, hunt:, name: "Blue Bandits") }
  let!(:other_team) { create(:team, hunt:, name: "Red Rockets") }

  before { Flipper.enable(:chat) }

  def checklist_path(team)
    "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"
  end

  def open_chat
    find("[data-testid='chat-pill']").click
    expect(page).to have_css("[data-testid='chat-sheet'].modal-open")
  end

  def set_name(name)
    fill_in "What should we call you?", with: name
    click_on "Save"
    expect(page).to have_text("Sending as #{name}")
  end

  def send_message(text)
    fill_in "message_content", with: text
    click_on "Send"
    expect(page).to have_css("[data-testid='chat-message'][data-own]", text: text)
  end

  def viewer_id
    page.driver.browser.manage.cookie_named("user_id")[:value]
  end

  def style_of(selector, property)
    find(selector).evaluate_script("getComputedStyle(this).#{property}")
  end

  def overlap?(selector, other, **options)
    rect = ->(element) { element.evaluate_script("this.getBoundingClientRect().toJSON()") }
    a = rect.call(find(selector))
    b = rect.call(find(other, **options))
    a["left"] < b["right"] && b["left"] < a["right"] && a["top"] < b["bottom"] && b["top"] < a["bottom"]
  end

  def box(selector)
    page.evaluate_script(<<~JS)
      (() => {
        const rect = document.querySelector(#{selector.to_json}).getBoundingClientRect()
        return {top: rect.top, bottom: rect.bottom, left: rect.left, right: rect.right, viewport: window.innerHeight}
      })()
    JS
  end

  def swipe_left(selector)
    page.execute_script(<<~JS, selector)
      const target = document.querySelector(arguments[0])
      const touch = (x) => new Touch({identifier: 1, target, clientX: x, clientY: 300})
      for (const [type, x] of [["touchstart", 300], ["touchend", 100]]) {
        target.dispatchEvent(new TouchEvent(type, {bubbles: true, changedTouches: [touch(x)], touches: type === "touchstart" ? [touch(x)] : []}))
      }
    JS
  end

  def on_screen?(rect)
    rect["top"] >= 0 && rect["bottom"] <= rect["viewport"]
  end

  def settle(selector)
    page.evaluate_async_script(<<~JS, selector)
      const done = arguments[arguments.length - 1]
      const animations = document.querySelector(arguments[0]).getAnimations({subtree: true})
      Promise.all(animations.map((animation) => animation.finished)).then(() => done())
    JS
  end

  # Headless Chrome has no on-screen keyboard, so the visual viewport is made to
  # shrink and scroll the way it does on iOS Safari and Chrome for Android.
  def keyboard(height, scrolled: 0)
    page.execute_script(<<~JS, height, scrolled)
      const viewport = window.visualViewport
      Object.defineProperty(viewport, "height", {configurable: true, value: window.innerHeight - arguments[0]})
      Object.defineProperty(viewport, "offsetTop", {configurable: true, value: arguments[1]})
      viewport.dispatchEvent(new Event("resize"))
      viewport.dispatchEvent(new Event("scroll"))
    JS
  end

  it "sends a named, team-coloured message that another viewer sees with an unread badge" do
    visit checklist_path(team)
    using_session(:other) do
      visit checklist_path(other_team)
      expect(page).to have_css("[data-testid='chat-pill']")
      expect(page).to have_css("[data-testid='chat-unread']", visible: :hidden)
    end

    open_chat
    expect(page).to have_text("Everyone in the hunt, 2 teams")
    expect(page).to have_text("No messages yet")
    set_name("Eric")
    expect(page).to have_text("Sending as Eric, Blue Bandits")
    send_message("Found the fountain!")
    expect(page).to have_css("[data-testid='chat-counter']", text: "0/280")
    within("[data-testid='chat-message']") do
      expect(page).to have_text("Blue Bandits")
      expect(page).to have_text("Eric")
      expect(page).to have_css("time", text: /\A\d{1,2}:\d{2}\z/)
    end
    expect(page).to have_css("[data-testid='chat-message']", count: 1)

    using_session(:other) do
      expect(page).to have_css("[data-testid='chat-unread']", text: "1")
      open_chat
      expect(page).to have_css("[data-testid='chat-message']:not([data-own])", text: "Found the fountain!")
      expect(page).to have_css("[data-testid='chat-unread']", visible: :hidden)
      expect(page).to have_css("[data-testid='sender-avatar'][src='#{hunt.messages.sole.avatar_url}']")
      set_name("Dana")
      send_message("Nice one")
    end

    expect(page).to have_css("[data-testid='chat-message']:not([data-own])", text: "Nice one")
    expect(page).to have_css("[data-testid='chat-message']", count: 2)

    click_on "Change name"
    set_name("Eric S")
    send_message("Still me")
    expect(hunt.messages.order(:id).pluck(:sender_name)).to eq(["Eric", "Dana", "Eric S"])

    find("[data-testid='chat-sheet'] button[aria-label='Close chat']", match: :first).click
    expect(page).not_to have_css("[data-testid='chat-sheet'].modal-open")
  end

  it "keeps the name and message fields above a phone's keyboard" do
    emulate_viewport(390, 844)
    visit checklist_path(team)
    open_chat
    expect(page).to have_field("What should we call you?")
    settle("[data-testid='chat-sheet']")

    keyboard(336)
    name_field = box("#chat_name_#{hunt.id}")
    expect(name_field["bottom"]).to be <= 508
    expect(box("[data-chat-target='box']")["top"]).to be >= 0
    set_name("Eric")

    message_field = box("#message_content")
    expect(message_field["bottom"]).to be <= 508

    keyboard(336, scrolled: 120)
    message_field = box("#message_content")
    expect(message_field["top"]).to be >= 120
    expect(message_field["bottom"]).to be <= 628
    expect(box("[data-chat-target='box']")["top"]).to be >= 120

    keyboard(0)
    expect(box("#message_content")["bottom"]).to be > 750
    expect(box("[data-chat-target='box']")["bottom"]).to eq(844)
  end

  it "keeps the team count in the header current as teams join" do
    visit checklist_path(team)
    open_chat
    expect(page).to have_text("Everyone in the hunt, 2 teams")

    using_session(:newcomer) do
      visit "/scavenger_hunts/#{hunt.code}"
      fill_in "Or start a new team", with: "Yellow Yetis"
      click_on "Join the hunt"
      expect(page).to have_text("Yellow Yetis")
    end

    expect(page).to have_text("Everyone in the hunt, 3 teams")
  end

  it "pins the organizer's announcement, shows it on the checklist and lets them remove messages" do
    visit checklist_path(team)
    hunt.update!(owner_id: viewer_id)
    create(:message, hunt:, content: "Who took the cones?", sender_name: "Dana", team: other_team)
    visit checklist_path(team)
    expect(page).not_to have_css("[data-testid='organizer-card']", text: /from the organizer/i)

    open_chat
    set_name("Host")
    send_message("Hi all, Host here")
    expect(page).to have_css("[data-testid='chat-message']:not([data-announcement])", text: "Hi all, Host here")
    expect(page).not_to have_css("[data-testid='chat-pinned']", text: "Hi all")

    find("[data-testid='chat-announcement-toggle']").click
    expect(page).to have_css("[data-testid='chat-announcement-toggle'][aria-pressed='true']")
    send_message("Pizza at 7 by the gazebo")
    expect(page).to have_css("[data-testid='chat-pinned']", text: "Pizza at 7 by the gazebo")
    expect(page).to have_css("[data-testid='chat-message'][data-announcement]", text: "Announcement")
    expect(page).to have_css("[data-testid='chat-message'][data-announcement] .message-avatar [data-testid='sender-avatar']", visible: :all)
    expect(page).to have_css("[data-testid='chat-message'][data-announcement] .message-avatar [data-testid='announcement-badge']", visible: :all)
    expect(page).to have_css("[data-testid='chat-announcement-toggle'][aria-pressed='false']")

    using_session(:other) do
      visit checklist_path(other_team)
      expect(page).to have_css("[data-testid='organizer-card']", text: /from the organizer/i)
      expect(page).to have_css("[data-sticky-header] [data-testid='organizer-card']", text: "Pizza at 7 by the gazebo")
      expect(page).not_to have_css("[data-testid='organizer-card']", text: "Hi all")
      expect(page).to have_css("[data-testid='chat-unread']", text: "3")
      expect(page).not_to have_css("[data-testid='chat-announcement-toggle']")
    end

    accept_confirm do
      within("[data-testid='chat-message']", text: "Who took the cones?") { find("[data-testid='chat-remove']").click }
    end
    expect(page).to have_css("[data-testid='chat-message'][data-removed]", text: "Message removed")
    expect(page).not_to have_text("Who took the cones?")

    using_session(:other) do
      open_chat
      expect(page).to have_css("[data-testid='chat-message'][data-removed]", text: "Message removed")
      expect(page).not_to have_css("[data-testid='chat-remove']", visible: :visible)
    end
  end

  describe "when a message cannot be sent" do
    it "keeps the text in the composer when the server answers with an error page" do
      calls = 0
      allow_any_instance_of(MessagesController).to receive(:create).and_wrap_original do |original, *args|
        calls += 1
        if calls == 1
          original.receiver.render(html: "<h1>Bad Gateway</h1>".html_safe, status: :bad_gateway)
        else
          original.call(*args)
        end
      end

      visit checklist_path(team)
      open_chat
      set_name("Eric")
      fill_in "message_content", with: "Anyone seen the cones?"
      click_on "Send"

      expect(page).to have_css("#chat_notice_#{hunt.id}", text: "Couldn't send. Tap send to try again.")
      expect(page).to have_field("message_content", with: "Anyone seen the cones?")
      expect(page).to have_css("[data-testid='chat-sheet'].modal-open")
      expect(page).not_to have_text("Bad Gateway")

      click_on "Send"
      expect(page).to have_css("[data-testid='chat-message'][data-own]", text: "Anyone seen the cones?")
      expect(page).not_to have_css("#chat_notice_#{hunt.id}", text: "Couldn't send")
      expect(page).to have_field("message_content", with: "")
    end

    it "keeps the text in the composer when the request never reaches the server" do
      visit checklist_path(team)
      open_chat
      set_name("Eric")
      fill_in "message_content", with: "Anyone seen the cones?"
      go_offline
      click_on "Send"

      expect(page).to have_css("#chat_notice_#{hunt.id}", text: "Couldn't send. Tap send to try again.")
      expect(page).to have_field("message_content", with: "Anyone seen the cones?")

      go_online
      click_on "Send"
      expect(page).to have_css("[data-testid='chat-message'][data-own]", text: "Anyone seen the cones?")
      expect(page).not_to have_css("#chat_notice_#{hunt.id}", text: "Couldn't send")
    end
  end

  it "loads earlier messages fifty at a time" do
    create_list(:message, 60, hunt:)
    oldest = hunt.messages.order(:id).first
    visit checklist_path(team)
    open_chat
    expect(page).to have_css("[data-testid='chat-message']", count: 50)
    expect(page).not_to have_css("##{ActionView::RecordIdentifier.dom_id(oldest)}")

    click_on "Show earlier"
    expect(page).to have_css("[data-testid='chat-message']", count: 60)
    expect(page).to have_css("##{ActionView::RecordIdentifier.dom_id(oldest)}")
    expect(page).not_to have_link("Show earlier")
  end

  it "re-fetches the sheet when the tab becomes visible again, keeping the draft and announcement mode" do
    visit checklist_path(team)
    hunt.update!(owner_id: viewer_id)
    visit checklist_path(team)
    open_chat
    set_name("Host")
    Message.suppressing_turbo_broadcasts { create(:message, hunt:, content: "Missed while away") }
    expect(page).not_to have_text("Missed while away")
    find("[data-testid='chat-announcement-toggle']").click
    fill_in "message_content", with: "Half a thought"

    page.execute_script(<<~JS)
      document.body.dataset.stale = "1"
      Object.defineProperty(document, "visibilityState", { value: "visible", configurable: true })
      document.dispatchEvent(new Event("visibilitychange"))
    JS
    expect(page).to have_no_css("body[data-stale]")
    expect(page).to have_text("Missed while away")
    expect(page).to have_field("message_content", with: "Half a thought")
    expect(page).to have_css("[data-testid='chat-announcement-toggle'][aria-pressed='true']")

    click_on "Send"
    expect(page).to have_css("[data-testid='chat-pinned']", text: "Half a thought")
    expect(page).to have_css("[data-testid='chat-announcement-toggle'][aria-pressed='false']")
  end

  context "in the presenter" do
    let!(:photo) { create(:photo_submission, item: hunt.items.first, team:) }

    before { hunt.update!(presentation_slide: "submission:#{photo.id}") }

    it "shows the chat on a watcher's phone but never on the big screen" do
      visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
      expect(page).to have_css("[data-testid='progress']")
      expect(page).not_to have_css("[data-testid='chat-pill']")

      visit "/scavenger_hunts/#{hunt.code}/presenter"
      expect(page).to have_css("[data-testid='chat-pill']")
      open_chat
      set_name("Eric")
      send_message("Great photo")
    end

    it "gives a watcher the organizer's chat controls when the remote is handed to them" do
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      open_chat
      set_name("Eric")
      expect(page).to have_no_css("[data-testid='chat-announcement-toggle']")

      hunt.reload.hand_remote_to!(viewer_id)

      expect(page).to have_css("[data-testid='presenting']", text: "You have the remote")
      expect(page).to have_css("[data-testid='chat-announcement-toggle']")
      send_message("Taking it from here")
    end

    it "keeps the organizer's megaphone when another phone takes the remote" do
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      hunt.update!(owner_id: viewer_id)
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      expect(page).to have_css("#presenter_stream[connected]", visible: :all)
      open_chat
      set_name("Host")
      expect(page).to have_css("[data-testid='chat-announcement-toggle']")

      hunt.reload.hand_remote_to!("the host's phone")

      expect(page).to have_css("[data-testid='presenting']", text: "Someone else has the remote")
      expect(page).to have_css("[data-testid='chat-announcement-toggle']")
      find("[data-testid='chat-announcement-toggle']").click
      send_message("Still announcing from the laptop")
      expect(page).to have_css("[data-testid='chat-pinned']", text: "Still announcing from the laptop")
    end

    it "takes a stand-in host's chat controls away when they hand the remote over" do
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      hunt.update!(remote_holder_id: viewer_id)
      create(:message, hunt:, content: "Who took the cones?", sender_name: "Dana", team: other_team)
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      expect(page).to have_css("#presenter_stream[connected]", visible: :all)
      open_chat
      set_name("Host")
      expect(page).to have_css("[data-testid='chat-announcement-toggle']")
      expect(page).to have_css("[data-testid='chat-remove']", visible: :visible)

      hunt.reload.hand_remote_to!("someone else")

      expect(page).to have_no_css("[data-testid='chat-announcement-toggle']")
      expect(page).to have_no_css("[data-testid='chat-remove']", visible: :visible)
    end

    it "fits the organizer's placeholders in the field beside the megaphone and attach buttons on a phone" do
      Flipper.enable(:chat_media)
      emulate_viewport(390, 844)
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      click_on "Take the remote"
      expect(page).to have_css("[data-chat-box][data-chat-organizer]", visible: :all)
      open_chat
      set_name("Host")
      expect(page).to have_css("[data-testid='chat-attach']")

      fits = <<~JS
        (() => {
          const input = document.querySelector("[data-chat-target='input']")
          const style = getComputedStyle(input)
          const context = document.createElement("canvas").getContext("2d")
          context.font = style.font
          const room = input.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)
          return context.measureText(input.placeholder).width <= room
        })()
      JS
      expect(page).to have_field("message_content", placeholder: "Message everyone")
      expect(page.evaluate_script(fits)).to be(true)

      find("[data-testid='chat-announcement-toggle']").click
      expect(page).to have_field("message_content", placeholder: "Announce to all")
      expect(page.evaluate_script(fits)).to be(true)
    end

    it "lets the host announce from the remote without leaving it" do
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      click_on "Take the remote"
      expect(page).to have_current_path("/scavenger_hunts/#{hunt.code}/presenter/remote")
      expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
      expect(page).to have_css("[data-testid='chat-pill']")
      expect(page).to have_css("#party_chat_#{hunt.id} turbo-cable-stream-source[connected]", visible: :all)
      expect(page).to have_css("[data-chat-box][data-chat-organizer]", visible: :all)
      expect(find("[data-testid='chat-pill']")[:class]).to include("bottom-[max(1rem,env(safe-area-inset-bottom))]")
      expect(overlap?("[data-testid='chat-pill']", "button", text: "Next")).to be(false)

      open_chat
      find("[data-testid='chat-sheet'] button[aria-label='Close chat']", match: :first).send_keys(:arrow_right)
      expect(page).to have_css("[data-testid='progress']", text: "Photo 2 of 4")
      expect(hunt.reload.presentation_slide).to eq("submission:#{photo.id}")
      set_name("Host")
      expect(page).to have_text("Sending as Host, Organizer")
      find("[data-testid='chat-announcement-toggle']").click
      send_message("Pizza at 7 by the gazebo")
      expect(page).to have_css("[data-testid='chat-pinned']", text: "Pizza at 7 by the gazebo")
      expect(page).to have_css("[data-testid='chat-message'][data-announcement]", text: "Announcement")
      expect(page).to have_css("#party_chat_title_#{hunt.id}", text: "Party chat")
      expect(style_of("#party_chat_title_#{hunt.id}", "color")).to eq(style_of("[data-testid='chat-sheet'] strong", "color"))
      expect(hunt.messages.sole).to have_attributes(organizer: true, announcement: true, team: nil)

      find("[data-testid='chat-sheet'] button[aria-label='Close chat']", match: :first).click
      expect(page).not_to have_css("[data-testid='chat-sheet'].modal-open")
      find("body").send_keys(:arrow_right)
      expect(page).to have_css("[data-testid='progress']", text: "Bonus points 3 of 4")
      click_on "Next"
      expect(page).to have_css("[data-testid='progress']", text: "Finale 4 of 4")
      expect(page).to have_current_path("/scavenger_hunts/#{hunt.code}/presenter/remote")
      expect(page).to have_css("[data-testid='chat-pill']")
    end

    it "keeps the pill clear of the slide, the controls and the most-loved print on a phone" do
      create(:vote, submission: photo)
      emulate_viewport(390, 844)
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      expect(page.evaluate_script("[window.innerWidth, window.innerHeight]")).to eq([390, 844])
      expect(page).to have_css("#presenter_stream[connected]", visible: :all)
      expect(page).to have_css("[data-testid='photo-slide'] figure img[src]")

      pill = box("[data-testid='chat-pill']")
      expect(on_screen?(pill)).to be(true)
      expect(overlap?("[data-testid='chat-pill']", "[data-testid='photo-slide'] figure")).to be(false)

      hunt.reload.present!("finale")
      expect(page).to have_css("[data-testid='most-loved']")
      expect(overlap?("[data-testid='chat-pill']", "[data-testid='most-loved']")).to be(false)

      click_on "Previous"
      expect(page).to have_css("[data-testid='live-pill']", text: "Browsing")
      expect(page).to have_css("[data-testid='bonus']")
      click_on "Previous"
      expect(page).to have_css("[data-testid='photo-slide'] figure img[src]")
      expect(page).to have_css("[data-testid='back-to-live']")

      pill = box("[data-testid='chat-pill']")
      back = box("[data-testid='back-to-live']")
      expect(overlap?("[data-testid='chat-pill']", "[data-testid='back-to-live']")).to be(false)
      expect(overlap?("[data-testid='chat-pill']", "[data-testid='photo-slide'] figure")).to be(false)
      expect(on_screen?(pill)).to be(true)
      expect(on_screen?(back)).to be(true)
      expect(on_screen?(box("a[aria-label='Previous slide']"))).to be(true)
      expect(on_screen?(box("a[aria-label='Next slide']"))).to be(true)

      open_chat
    end

    it "ignores swipes that start inside the open chat sheet" do
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      expect(page).to have_css("[data-testid='live-pill']", text: "Live")
      open_chat
      expect(page).to have_css("[data-chat-box]")

      swipe_left("[data-chat-box]")
      sleep 0.5
      expect(page).to have_css("[data-testid='live-pill']", text: "Live")
      expect(page).to have_css("[data-testid='chat-sheet'].modal-open")

      find("[data-testid='chat-sheet'] button[aria-label='Close chat']", match: :first).click
      swipe_left("[data-testid='photo-slide']")
      expect(page).to have_css("[data-testid='live-pill']", text: "Browsing")
    end

    it "reloads the chat for a handover that lands before the sheet has loaded" do
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      expect(page).to have_css("#presenter_stream[connected]", visible: :all)
      expect(page).to have_css("[data-chat-box]", visible: :all)
      page.execute_script("document.querySelector('[data-chat-box]').remove()")

      hunt.reload.hand_remote_to!(viewer_id)

      expect(page).to have_css("[data-testid='presenting']", text: "You have the remote")
      open_chat
      set_name("Eric")
      expect(page).to have_css("[data-testid='chat-announcement-toggle']")
    end
  end

  it "lets an organizer chat from the hunt page without borrowing a team's name" do
    visit checklist_path(team)
    hunt.update!(owner_id: viewer_id)
    visit checklist_path(team)
    expect(page).to have_css("[data-testid='chat-pill'].bottom-4")
    click_on "Teams"
    expect(page).to have_button("Join the hunt")
    expect(page).to have_css("[data-testid='chat-pill'].bottom-24")
    expect(overlap?("[data-testid='chat-pill']", ".bottom-bar")).to be(false)

    open_chat
    set_name("Host")
    expect(page).to have_text("Sending as Host, Organizer")
    send_message("Welcome, everyone")
    within("[data-testid='chat-message']") do
      expect(page).to have_text("Organizer")
      expect(page).not_to have_text("Blue Bandits")
    end

    using_session(:other) do
      visit "/scavenger_hunts/#{hunt.code}"
      expect(page).to have_button("Join the hunt")
      expect(page).not_to have_css("[data-testid='chat-pill']")

      visit "/scavenger_hunts/#{hunt.code}/results"
      expect(page).to have_css("[data-testid='chat-unread']", text: "1")
      open_chat
      expect(page).to have_css("[data-testid='chat-message']:not([data-own])", text: "Welcome, everyone")
      expect(page).not_to have_css("[data-testid='chat-announcement-toggle']")
    end
  end

  it "stays hidden when the hunt turned chat off" do
    hunt.update!(chat_enabled: false)
    visit checklist_path(team)
    expect(page).to have_text("Tap an item")
    expect(page).not_to have_css("[data-testid='chat-pill']")
    expect(page).not_to have_css("[data-testid='organizer-card']")
  end

  it "can be switched off when creating a hunt" do
    visit "/"
    click_on "Start a hunt", match: :first
    within(first("[data-testid='template']")) { click_on "Use this list" }
    fill_in("Hunt name", with: "Quiet Hunt")
    find("input#hunt_chat_enabled", visible: false).execute_script("this.checked = false")
    click_on "Create hunt"
    expect(page).to have_text("Quiet Hunt")
    expect(Hunt.last.chat_enabled).to be(false)
  end

  describe "photos and videos" do
    before { Flipper.enable(:chat_media) }

    def open_chat_when_connected
      expect(page).to have_css("#party_chat_#{hunt.id} turbo-cable-stream-source[connected]", visible: :all)
      open_chat
    end

    it "enlarges a chat photo to fill the screen and closes back to the chat" do
      create(:message, :with_photo, hunt:, content: "Look at this")
      visit checklist_path(team)
      open_chat_when_connected
      expect(page).to have_css("[data-testid='chat-message'] [data-testid='chat-media']")
      find("[data-testid='chat-media']").click
      expect(page).to have_css("[data-testid='media-viewer'][open] img[src*='/rails/active_storage/']")
      expect(page).to have_css("[data-testid='media-viewer-caption']", text: "Look at this")
      page.driver.browser.action.send_keys(:escape).perform
      expect(page).to have_no_css("[data-testid='media-viewer'][open]")
      expect(page).to have_css("[data-testid='chat-sheet'].modal-open")
    end

    it "wraps a long caption to the photo's width instead of widening the bubble" do
      create(:message, :with_photo, hunt:, content: "Snow angel for the bonus round! Sidewalk edition and a very long caption to wrap")
      emulate_viewport(390, 844)
      visit checklist_path(team)
      open_chat_when_connected
      expect(page).to have_css("[data-testid='chat-media']")

      widths = page.evaluate_script(<<~JS)
        (() => {
          const bubble = document.querySelector("[data-testid='chat-message'] .message-bubble")
          const media = bubble.querySelector("[data-testid='chat-media']")
          return {bubble: bubble.getBoundingClientRect().width, media: media.getBoundingClientRect().width}
        })()
      JS
      expect(widths["bubble"]).to be <= widths["media"] + 8 + 1
    end

    it "closes the viewer with its close button" do
      create(:message, :with_photo, hunt:)
      visit checklist_path(team)
      open_chat_when_connected
      find("[data-testid='chat-media']").click
      find("[data-testid='media-viewer-close']").click
      expect(page).to have_no_css("[data-testid='media-viewer'][open]")
    end

    it "plays a chat video in the viewer" do
      message = create(:message, :with_video, hunt:)
      TranscodeVideoJob.perform_now(message)
      visit checklist_path(team)
      open_chat_when_connected
      expect(page).to have_css("[data-testid='chat-media'] img")
      find("[data-testid='chat-media']").click
      expect(page).to have_css("[data-testid='media-viewer'][open] video[src*='/rails/active_storage/']")
    end

    it "keeps keyboard focus inside the viewer so its video controls are reachable" do
      message = create(:message, :with_video, hunt:)
      TranscodeVideoJob.perform_now(message)
      visit checklist_path(team)
      open_chat_when_connected
      find("[data-testid='chat-media']").click
      expect(page).to have_css("[data-testid='media-viewer'][open] video")
      find("[data-testid='media-viewer-close']").send_keys(:tab)
      expect(page.evaluate_script("document.activeElement.closest('[data-testid=media-viewer]') !== null")).to be(true)
      expect(page.evaluate_script("document.activeElement.tagName")).to eq("VIDEO")
    end

    it "shows a processing tile until the video can play, then the poster" do
      allow(TranscodeVideoJob).to receive(:perform_later)
      message = create(:message, :with_video, hunt:)
      visit checklist_path(team)
      open_chat_when_connected
      expect(page).to have_css("[data-testid='chat-media-processing']", text: "Processing video")
      expect(page).to have_no_css("button[data-testid='chat-media']")
      TranscodeVideoJob.perform_now(message)
      expect(page).to have_css("button[data-testid='chat-media'] img")
      expect(page).to have_no_text("Processing video")
    end

    describe "attaching from the composer" do
      def open_composer
        visit checklist_path(team)
        open_chat_when_connected
        set_name("Eric")
      end

      def attach_media(fixture = "test.jpg")
        attach_file "chat-media-field", Rails.root.join("spec/fixtures", fixture), make_visible: true
      end

      def attach_photo
        attach_media
        expect(page).to have_css("[data-testid='chat-media-preview'] img")
        expect(page).to have_css("[data-testid='chat-media-preview']", text: "Photo ready")
      end

      def record_picker_opens
        page.execute_script("HTMLInputElement.prototype.click = function () { window.clickedField = this.id }")
      end

      def choose_from_sheet(choice)
        page.execute_script("window.clickedField = null")
        find("[data-testid='chat-attach']").click
        within("[data-testid='chat-capture-sheet'][open]") { click_on choice }
        expect(page).to have_no_css("[data-testid='chat-capture-sheet'][open]")
        expect(page.evaluate_script("window.clickedField")).to eq("chat-media-field")
        expect(page).to have_css("form[data-capturing] #chat-media-field", visible: :all)
      end

      it "offers the camera for a photo, the camera for a video, or the saved photos from the attach button" do
        open_composer
        record_picker_opens
        find("[data-testid='chat-attach']").click

        sheet = find("[data-testid='chat-capture-sheet'][open]")
        expect(sheet).to have_text("Party chat")
        expect(sheet).to have_css("h3", text: "Add a photo or video")
        expect(sheet).to have_button("Take a photo")
        expect(sheet).to have_button("Record a video")
        expect(sheet).to have_button("Choose from your photos")
        expect(sheet).to have_text("One photo or video per message. Videos up to #{PlayableMedia::MAX_VIDEO_SECONDS} seconds.")
        expect(page.evaluate_script("window.clickedField")).to be_nil
        sheet.send_keys(:escape)
        expect(page).to have_no_css("[data-testid='chat-capture-sheet'][open]")

        choose_from_sheet("Take a photo")
        expect(page).to have_css("#chat-media-field[accept='image/*'][capture='environment']", visible: :all)

        choose_from_sheet("Record a video")
        expect(page).to have_css("#chat-media-field[accept='video/*'][capture='environment']", visible: :all)

        choose_from_sheet("Choose from your photos")
        field = find("#chat-media-field", visible: :all)
        expect(field[:accept]).to eq(PlayableMedia::LIBRARY_TYPES.join(","))
        expect(field[:capture]).to be_nil
        expect(page).to have_css("[data-testid='chat-sheet'].modal-open")

        attach_photo
        click_on "Send"
        expect(page).to have_css("[data-testid='chat-message'][data-own] button[data-testid='chat-media'] img")
        expect(hunt.messages.sole.media).to be_attached
      end

      it "closes the capture sheet on Escape or a backdrop tap and keeps the chat open" do
        open_composer
        find("[data-testid='chat-attach']").click
        expect(page).to have_css("[data-testid='chat-capture-sheet'][open]")
        page.send_keys(:escape)
        expect(page).to have_no_css("[data-testid='chat-capture-sheet'][open]")
        expect(page).to have_css("[data-testid='chat-sheet'].modal-open")

        find("[data-testid='chat-attach']").click
        expect(page).to have_css("[data-testid='chat-capture-sheet'][open]")
        page.driver.browser.action.move_to_location(5, 5).click.perform
        expect(page).to have_no_css("[data-testid='chat-capture-sheet'][open]")
        expect(page).to have_css("[data-testid='chat-sheet'].modal-open")
        expect(page).to have_no_css("form[data-capturing]", visible: :all)
      end

      it "sends a photo with a caption" do
        open_composer
        expect(page).to have_field("message_content", placeholder: "Message everyone")
        attach_photo
        expect(page).to have_field("message_content", placeholder: "Add a caption")
        expect(page).to have_button("Remove the photo")
        fill_in "message_content", with: "Found the inflatable Grinch"
        click_on "Send"

        expect(page).to have_css("[data-testid='chat-message'][data-own] button[data-testid='chat-media'] img")
        expect(page).to have_css("[data-testid='chat-message'][data-own]", text: "Found the inflatable Grinch")
        expect(page).to have_no_css("[data-testid='chat-media-preview']")
        expect(page).to have_field("message_content", with: "", placeholder: "Message everyone")
        message = hunt.messages.sole
        expect(message.content).to eq("Found the inflatable Grinch")
        expect(message.media).to be_attached
      end

      it "sends a photo with no caption" do
        open_composer
        attach_photo
        click_on "Send"

        expect(page).to have_css("[data-testid='chat-message'][data-own] button[data-testid='chat-media'] img")
        expect(hunt.messages.sole.content).to be_blank
      end

      it "drops the photo when it is removed before sending" do
        open_composer
        attach_photo
        click_on "Remove the photo"

        expect(page).to have_no_css("[data-testid='chat-media-preview']")
        expect(page).to have_field("message_content", placeholder: "Message everyone")
        fill_in "message_content", with: "Just words"
        click_on "Send"
        expect(page).to have_css("[data-testid='chat-message'][data-own]", text: "Just words")
        expect(hunt.messages.sole.media).not_to be_attached
      end

      it "sends a video and shows it processing", :test_queue_adapter do
        open_composer
        attach_media("video.mp4")
        expect(page).to have_css("[data-testid='chat-media-preview'] video", visible: :all)
        expect(page).to have_css("[data-testid='chat-media-preview']", text: "Video ready")
        expect(page).to have_button("Remove the video")
        click_on "Send"

        expect(page).to have_css("[data-testid='chat-message'][data-own] [data-testid='chat-media-processing']")
        expect(hunt.messages.sole).to be_video
      end

      it "keeps an attached photo when the chat reloads before sending" do
        open_composer
        fill_in "message_content", with: "Half a caption"
        attach_photo
        Message.suppressing_turbo_broadcasts { create(:message, hunt:, content: "Missed while away") }

        page.execute_script(<<~JS)
          Object.defineProperty(document, "visibilityState", { value: "visible", configurable: true })
          document.dispatchEvent(new Event("visibilitychange"))
        JS
        expect(page).to have_text("Missed while away")
        expect(page).to have_css("[data-testid='chat-media-preview'] img")
        expect(page).to have_css("[data-testid='chat-media-preview']", text: "Photo ready")
        expect(page).to have_field("message_content", with: "Half a caption", placeholder: "Add a caption")

        click_on "Send"
        expect(page).to have_css("[data-testid='chat-message'][data-own] button[data-testid='chat-media'] img")
        expect(hunt.messages.last.content).to eq("Half a caption")
        expect(hunt.messages.last.media).to be_attached
      end

      it "holds a chat reload until a running upload finishes" do
        open_composer
        page.execute_script(<<~JS)
          const send = XMLHttpRequest.prototype.send
          XMLHttpRequest.prototype.send = function (...args) { setTimeout(() => send.apply(this, args), 1500) }
        JS
        attach_media
        expect(page).to have_css("[data-testid='chat-media-preview']", text: "Uploading photo")
        expect(page).to have_button("Send", disabled: true)
        Message.suppressing_turbo_broadcasts { create(:message, hunt:, content: "Missed while away") }

        page.execute_script(<<~JS)
          Object.defineProperty(document, "visibilityState", { value: "visible", configurable: true })
          document.dispatchEvent(new Event("visibilitychange"))
        JS
        expect(page).to have_css("[data-testid='chat-media-preview']", text: "Photo ready", wait: 10)
        expect(page).to have_text("Missed while away")
        expect(page).to have_css("[data-testid='chat-media-preview'] img")

        click_on "Send"
        expect(page).to have_css("[data-testid='chat-message'][data-own] button[data-testid='chat-media'] img")
        expect(hunt.messages.last.media).to be_attached
      end

      def tab_returns
        page.execute_script(<<~JS)
          Object.defineProperty(document, "visibilityState", { value: "visible", configurable: true })
          document.dispatchEvent(new Event("visibilitychange"))
        JS
      end

      def stall_uploads
        page.execute_script("XMLHttpRequest.prototype.send = function () {}")
      end

      it "catches up when the composer is replaced while a reload is held for an upload" do
        open_composer
        stall_uploads
        attach_media
        expect(page).to have_css("[data-testid='chat-media-preview']", text: "Uploading photo")
        Message.suppressing_turbo_broadcasts { create(:message, hunt:, content: "Missed while away") }
        tab_returns
        expect(page).to have_no_text("Missed while away")

        click_on "Change name"
        set_name("Eric S")
        expect(page).to have_text("Missed while away")
        expect(page).to have_text("Sending as Eric S, Blue Bandits")

        Message.suppressing_turbo_broadcasts { create(:message, hunt:, content: "Later news") }
        tab_returns
        expect(page).to have_text("Later news")
      end

      it "catches up when the capture hold is cleared from outside" do
        open_composer
        page.execute_script("document.getElementById('chat-media-field').form.setAttribute('data-capturing', '')")
        Message.suppressing_turbo_broadcasts { create(:message, hunt:, content: "Missed while away") }
        tab_returns
        expect(page).to have_no_text("Missed while away")

        page.execute_script("document.querySelector('[data-capturing]').removeAttribute('data-capturing')")
        expect(page).to have_text("Missed while away")

        Message.suppressing_turbo_broadcasts { create(:message, hunt:, content: "Later news") }
        tab_returns
        expect(page).to have_text("Later news")
      end

      it "drops the earlier attachment as soon as another is picked" do
        open_composer
        attach_photo
        expect(page.evaluate_script("document.getElementById('chat-media-field').files.length")).to eq(0)
        stall_uploads
        attach_media("video.mp4")

        expect(page).to have_css("[data-testid='chat-media-preview']", text: "Uploading video")
        expect(page).to have_button("Send", disabled: true)
        expect(find("#message_media", visible: :all).value).to eq("")
      end

      it "clears the attachment and says why when a picked file is refused" do
        open_composer
        attach_photo
        attach_media("avatar.svg")

        expect(page).to have_css("#chat_notice_#{hunt.id}", text: "That image type can't be used. Try a JPEG, PNG or HEIC photo.")
        expect(page).to have_no_css("[data-testid='chat-media-preview']")
        expect(find("#message_media", visible: :all).value).to eq("")
        expect(page).to have_button("Send", disabled: false)
      end

      it "says why when an upload fails and keeps the caption" do
        open_composer
        fill_in "message_content", with: "Look at this"
        page.execute_script("document.querySelector('[data-controller~=chat-media]').dataset.chatMediaDirectUploadUrlValue = '/rails/active_storage/direct_uploads/unreachable'")
        attach_media

        expect(page).to have_css("#chat_notice_#{hunt.id}", text: "Your photo couldn't be uploaded. Check your connection and try again.", wait: 10)
        expect(page).to have_field("message_content", with: "Look at this")
        expect(page).to have_no_css("[data-testid='chat-media-preview']")
        expect(hunt.messages).to be_empty
      end

      it "lets the organizer announce a photo with no caption" do
        visit checklist_path(team)
        hunt.update!(owner_id: viewer_id)
        visit checklist_path(team)
        open_chat_when_connected
        set_name("Host")
        find("[data-testid='chat-announcement-toggle']").click
        attach_photo
        click_on "Send"

        expect(page).to have_css("[data-testid='chat-message'][data-announcement] button[data-testid='chat-media'] img")
        expect(page).to have_css("[data-testid='chat-pinned']", text: "Sent a photo")
        expect(hunt.messages.sole).to have_attributes(announcement: true, content: be_blank)
      end
    end
  end

  it "has no attach button when chat_media is off" do
    visit checklist_path(team)
    open_chat
    set_name("Eric")
    expect(page).to have_css("#message_content")
    expect(page).to have_no_css("[data-testid='chat-attach']")
    expect(page).to have_no_css("#chat-media-field", visible: :all)
  end
end
