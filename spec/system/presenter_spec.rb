# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Presenter" do
  let(:hunt) { create(:hunt, owner_id: "host", remote_holder_id: "host") }
  let(:team) { create(:team, hunt:) }

  before do
    @video = create(:video_submission, item: hunt.items.first, team:)
    @photo = create(:photo_submission, item: hunt.items.second, team:)
    hunt.update!(presentation_slide: "submission:#{@video.id}")
  end

  def viewer_id
    page.driver.browser.manage.cookie_named("user_id")[:value]
  end

  def video_paused?
    page.evaluate_script("document.querySelector('video').paused")
  end

  def video_error
    page.evaluate_script("document.querySelector('video').error?.code")
  end

  it "shows the slide without controls on the big screen and follows the remote" do
    visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"

    expect(page).to have_css("[data-testid='progress']", text: "Video 2 of 6")
    expect(page).to have_css("video:not([autoplay])[playsinline][preload='metadata']")
    expect(page).not_to have_button("Previous")
    expect(page).not_to have_css("[data-testid='vote-menu']")
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    expect(video_paused?).to be(true)
    expect(video_error).to be_nil

    hunt.reload.playback!("play")
    expect(page).to have_css("[data-playback-state-value='playing']")
    expect(video_paused?).to be(false)

    hunt.reload.playback!("pause")
    expect(page).to have_css("[data-playback-state-value='paused']")
    expect(video_paused?).to be(true)

    hunt.reload.present!("submission:#{@photo.id}")
    expect(page).to have_css("[data-testid='progress']", text: "Photo 4 of 6")
    expect(page).to have_css("img#submission_#{@photo.id}_photo")
  end

  it "offers a tap to enable sound when the browser blocks audible playback" do
    visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    page.execute_script(<<~JS)
      const play = HTMLMediaElement.prototype.play
      HTMLMediaElement.prototype.play = function () {
        if (!this.muted && !window.userGestureSeen) {
          return Promise.reject(new DOMException("blocked", "NotAllowedError"))
        }
        return play.call(this)
      }
      document.addEventListener("click", () => { window.userGestureSeen = true }, true)
    JS
    expect(page).not_to have_button("Tap to enable sound")

    hunt.reload.playback!("play")
    hunt.reload.playback!("unmute")
    expect(page).to have_button("Tap to enable sound")
    expect(page.evaluate_script("document.querySelector('video').muted")).to be(true)
    expect(video_paused?).to be(false)

    click_on "Tap to enable sound"
    expect(page).not_to have_button("Tap to enable sound")
    expect(page.evaluate_script("document.querySelector('video').muted")).to be(false)
    expect(video_paused?).to be(false)

    hunt.reload.playback!("pause")
    expect(page).to have_css("[data-playback-state-value='paused']")
    expect(video_paused?).to be(true)
  end

  it "never starts the video on a watcher's phone" do
    hunt.update!(presentation_playback: "playing", playback_started_at: Time.current)

    visit "/scavenger_hunts/#{hunt.code}/presenter"

    expect(page).to have_css("video[controls]")
    expect(page).to have_css("button[aria-label='Play video']")
    expect(page).to have_css("[data-testid='vote-menu']")
    expect(video_paused?).to be(true)
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)

    find("button[aria-label='Play video']").click
    expect(page).not_to have_css("button[aria-label='Play video']")
    expect(video_paused?).to be(false)

    hunt.reload.playback!("replay")
    expect(page).to have_css("[data-playback-version-value='1']")
    expect(page).not_to have_css("button[aria-label='Play video']")
    expect(video_paused?).to be(false)
  end

  it "hands the remote to whoever takes it" do
    visit "/scavenger_hunts/#{hunt.code}/presenter"
    expect(page).to have_text("Someone else has the remote")

    click_on "Take the remote"

    expect(page).to have_current_path("/scavenger_hunts/#{hunt.code}/presenter/remote")
    expect(page).to have_button("Next")
    expect(page).to have_button("Play on the big screen")
    expect(hunt.reload).to have_attributes(remote_holder_id: viewer_id, owner_id: "host")
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)

    click_on "Next"
    expect(page).to have_css("[data-testid='progress']", text: "Item 3 of 6")
    expect(page).to have_current_path("/scavenger_hunts/#{hunt.code}/presenter/remote")
    expect(hunt.reload.presentation_slide).to eq("item:#{hunt.items.second.id}")
  end

  it "opens each item with a title card and closes with the winner" do
    hunt.update!(presentation_slide: nil)
    create(:vote, submission: @photo, value: "love")
    points = hunt.categories.first.points

    using_session(:big_screen) do
      visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
      expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
      expect(page).to have_css("[data-testid='progress']", text: "Item 1 of 6")
      expect(page).to have_css("[data-testid='title-card']", text: /next up/i)
      expect(page).to have_css("[data-testid='title-card']", text: hunt.items.first.name)
      expect(page).to have_css("[data-testid='title-card-summary']", text: "Found by 1 of 1 team, #{points} #{"point".pluralize(points)} each")
      expect(page).to have_css("[data-testid='title-card'] figure img, [data-testid='title-card'] figure svg")
    end

    visit "/scavenger_hunts/#{hunt.code}/presenter"
    click_on "Take the remote"
    expect(page).to have_css("[data-testid='current-item']", text: hunt.items.first.name)
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)

    click_on "Next"
    expect(page).to have_css("[data-testid='progress']", text: "Video 2 of 6")
    using_session(:big_screen) do
      expect(page).to have_css("[data-testid='progress']", text: "Video 2 of 6")
      expect(page).to have_css("figure#submission_#{@video.id}_print.print-enter video")
      expect(page).to have_css("link[rel='preload'][as='image'][href='#{@photo.large_variant_url}']", visible: false)
    end

    click_on "Next"
    expect(page).to have_css("[data-testid='progress']", text: "Item 3 of 6")
    using_session(:big_screen) do
      expect(page).to have_css("#item_#{hunt.items.second.id}_card.print-enter", text: hunt.items.second.name)
      expect(page).to have_css("link[rel='preload'][as='image'][href='#{@photo.large_variant_url}']", visible: false)
    end

    click_on "Next"
    expect(page).to have_css("[data-testid='progress']", text: "Photo 4 of 6")
    using_session(:big_screen) do
      expect(page).to have_css("figure#submission_#{@photo.id}_print.print-enter img#submission_#{@photo.id}_photo")
      expect(page).to have_no_css(".print-pending")
      expect(page).to have_css("[data-testid='love-count']", text: "1 love")
      expect(page).to have_css("[data-testid='flag-count']", text: "0 of 1 flags")
    end

    using_session(:watcher) do
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      expect(page).to have_css("[data-vote-submission-id-value='#{@photo.id}']")
      find("[data-testid='vote-menu-love-button']").click
      expect(page).to have_css("[data-vote-value-value='love']")
    end
    using_session(:big_screen) do
      expect(page).to have_css("[data-testid='reaction'][data-reaction-kind='love']")
      expect(page).to have_css("[data-testid='love-count']", text: "2 loves")
      expect(page).to have_no_css("[data-testid='reaction']", wait: 5)
    end
    using_session(:watcher) do
      click_on "Flag it"
      expect(page).to have_button("Flagged")
    end
    using_session(:big_screen) do
      expect(page).to have_css("[data-testid='reaction'][data-reaction-kind='flag']")
      expect(page).to have_css("[data-testid='flag-count']", text: "1 of 1 flags")
      expect(page).to have_css("[data-testid='doesnt-count']", text: /doesn't count/i)
      expect(page).to have_css("[data-testid='love-count']", text: "1 love")
    end

    click_on "Next"
    expect(page).to have_css("[data-testid='progress']", text: "Bonus points 5 of 6")
    expect(page).to have_css("[data-testid='current-item']", text: "Bonus points")
    using_session(:big_screen) do
      expect(page).to have_css("[data-testid='bonus']", text: "Any bonus points will appear here")
    end

    click_on "Next"
    expect(page).to have_css("[data-testid='progress']", text: "Finale 6 of 6")
    expect(page).to have_css("[data-testid='current-item']", text: "First place")
    using_session(:big_screen) do
      expect(page).to have_css("#finale_card.print-enter", text: /first place/i)
      expect(page).to have_css("[data-testid='winner-name']", text: team.name)
      expect(page).to have_css("[data-testid='finale']", text: "#{team.score} #{"point".pluralize(team.score)}")
      expect(page).to have_css("[data-testid='most-loved']", text: "1 love")
      expect(page).to have_css("[data-testid='confetti'] .confetti", visible: :all, minimum: 10)
      expect(page).to have_link("Results", href: "/scavenger_hunts/#{hunt.code}/results")
    end

    click_on "Next"
    expect(page).to have_css("[data-testid='progress']", text: "Item 1 of 6")
  end

  it "lets the remote holder reveal the sealed winners with one tap" do
    hunt.update!(lock_password: "hunter2", presentation_slide: "submission:#{@photo.id}")

    using_session(:big_screen) do
      visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
      expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
      expect(page).to have_css("[data-testid='progress']", text: "Photo 4 of 6")
    end

    visit "/scavenger_hunts/#{hunt.code}/presenter"
    find("summary", text: "Take the remote").click
    fill_in "Results password", with: "hunter2"
    click_on "Take it"
    expect(page).to have_current_path("/scavenger_hunts/#{hunt.code}/presenter/remote")
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    expect(page).to have_css("[data-testid='up-next']", text: "Winner reveal, sealed")

    click_on "Next"
    expect(page).to have_css("[data-testid='progress']", text: "Bonus points 5 of 6")
    click_on "Next"
    expect(page).to have_css("[data-testid='progress']", text: "Finale 6 of 6")
    expect(page).to have_css("[data-testid='current-item']", text: "Winner reveal")
    expect(page).to have_css("[data-testid='reveal-panel']", text: "sealed envelope")
    expect(page).to have_no_text(team.name)
    using_session(:big_screen) do
      expect(page).to have_css("#finale_sealed_card.print-enter", text: /and the winner is/i)
      expect(page).to have_css("[data-testid='confetti'] .confetti", visible: :all, minimum: 10)
      expect(page).to have_no_text(team.name)
    end

    click_on "Reveal the winners"
    within("[data-testid='reveal-sheet']") do
      expect(page).to have_text("#{team.name}, #{team.score} #{"point".pluralize(team.score)}")
      click_on "Reveal now"
    end

    expect(page).to have_css("[data-testid='current-item']", text: "First place")
    expect(page).to have_no_css("[data-testid='reveal-panel']")
    expect(page).to have_no_css("[data-testid='reveal-sheet']", visible: :visible)
    expect(hunt.reload).to have_attributes(password_entered: true, password_entered_for_leaderboard: true, presentation_slide: "finale")
    using_session(:big_screen) do
      expect(page).to have_css("#finale_card.print-enter", text: /first place/i)
      expect(page).to have_css("[data-testid='winner-name']", text: team.name)
      expect(page).to have_no_css("[data-testid='sealed-finale']")
    end
  end

  it "keeps the reveal sheet open when the show refreshes underneath it" do
    hunt.update!(lock_password: "hunter2", presentation_slide: "finale", remote_holder_id: nil)

    visit "/scavenger_hunts/#{hunt.code}/presenter"
    find("summary", text: "Take the remote").click
    fill_in "Results password", with: "hunter2"
    click_on "Take it"
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    click_on "Reveal the winners"
    expect(page).to have_css("[data-testid='reveal-sheet']", visible: :visible)

    hunt.reload.update!(screen_chat: "off")
    hunt.broadcast_presentation_update
    sleep 0.5

    expect(page).to have_css("[data-testid='reveal-sheet']", visible: :visible)
  end

  it "fits a long team name in the title card captions on the big screen and on a phone" do
    team.update!(name: "Green Machine")
    hunt.update!(presentation_slide: "item:#{hunt.items.first.id}")
    overflow = <<~JS
      (() => {
        const caption = document.querySelector("[data-testid='title-card'] figcaption span")
        return caption.scrollWidth > caption.clientWidth + 1 || caption.scrollHeight > caption.clientHeight + 1
      })()
    JS

    emulate_viewport(1920, 1080)
    visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
    expect(page).to have_css("[data-testid='title-card'] figcaption", text: "Green Machine")
    expect(page.evaluate_script(overflow)).to be(false)

    emulate_viewport(390, 844)
    visit "/scavenger_hunts/#{hunt.code}/presenter"
    expect(page).to have_css("[data-testid='title-card'] figcaption", text: "Green Machine")
    expect(page.evaluate_script(overflow)).to be(false)
  end

  it "shows the host what is coming next and jumps to any item" do
    visit "/scavenger_hunts/#{hunt.code}/presenter"
    click_on "Take the remote"
    expect(page).to have_css("[data-testid='progress']", text: "Video 2 of 6")
    expect(page).to have_css("[data-testid='up-next']")
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)

    within("[data-testid='up-next']") do
      expect(page).to have_button(text: hunt.items.second.name)
      expect(page).to have_button(text: /#{team.name}, photo 4 of 6/)
      expect(page).to have_button(text: "Winner reveal")
      click_on "Jump to any item"
    end
    within("[data-testid='item-list']") do
      expect(page).to have_css("[aria-current='true']", text: hunt.items.first.name)
      click_on hunt.items.second.name
    end
    expect(page).to have_css("[data-testid='progress']", text: "Item 3 of 6")
    expect(page).to have_no_css("[data-testid='item-list']", visible: :visible)

    within("[data-testid='up-next']") do
      click_on "Winner reveal"
    end
    expect(page).to have_css("[data-testid='progress']", text: "Finale 6 of 6")
    expect(page).to have_css("[data-testid='up-next']", text: "This is the last slide")

    within("[data-testid='up-next']") { click_on "Jump to any item" }
    within("[data-testid='item-list']") do
      expect(page).to have_no_css("[aria-current='true']")
      click_on hunt.items.first.name
    end
    expect(page).to have_css("[data-testid='progress']", text: "Item 1 of 6")
  end

  it "lets a watcher browse earlier slides and come back to live" do
    hunt.update!(presentation_slide: "submission:#{@photo.id}")

    visit "/scavenger_hunts/#{hunt.code}/presenter"
    expect(page).to have_css("[data-testid='live-pill']", text: "Live")
    expect(page).to have_css("[data-testid='progress']", text: "Photo 4 of 6")
    expect(page).not_to have_link("Back to live")
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)

    click_on "Previous"
    expect(page).to have_css("[data-testid='live-pill']", text: "Browsing")
    expect(page).to have_css("[data-testid='progress']", text: "Item 3 of 6")
    expect(page).to have_css("[data-testid='title-card']", text: hunt.items.second.name)
    expect(page).to have_link("Back to live, now on 4 of 6")

    click_on "Previous"
    expect(page).to have_css("[data-testid='progress']", text: "Video 2 of 6")
    expect(page).to have_css("[data-vote-submission-id-value='#{@video.id}']")

    find("[data-testid='vote-menu-love-button']").click
    expect(page).to have_css("[data-vote-submission-id-value='#{@video.id}'][data-vote-value-value='love']")
    expect(@video.votes.loved.count).to eq(1)
    expect(@photo.votes.count).to eq(0)

    hunt.reload.present!("finale")
    expect(page).to have_link("Back to live, now on 6 of 6")
    expect(page).to have_css("[data-testid='live-pill']", text: "Browsing")
    expect(page).to have_css("[data-testid='progress']", text: "Video 2 of 6")

    click_on "Back to live, now on 6 of 6"
    expect(page).to have_css("[data-testid='live-pill']", text: "Live")
    expect(page).to have_css("[data-testid='progress']", text: "Finale 6 of 6")
    expect(page).to have_css("[data-testid='finale']", text: /first place/i)
    expect(page).not_to have_link("Back to live")

    hunt.reload.present!("submission:#{@video.id}")
    expect(page).to have_css("[data-testid='progress']", text: "Video 2 of 6")
    expect(page).to have_css("[data-testid='live-pill']", text: "Live")
  end

  describe "chat spotlight" do
    before do
      Flipper.enable(:chat)
      Flipper.enable(:chat_media)
      hunt.update!(presentation_slide: "submission:#{@photo.id}")
    end

    def watch_the_big_screen
      using_session(:big_screen) do
        visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
        expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
      end
    end

    def take_the_remote
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      click_on "Take the remote"
      expect(page).to have_current_path("/scavenger_hunts/#{hunt.code}/presenter/remote")
      expect(page).to have_css("#presenter_stream[connected]", visible: :all)
    end

    def open_chat
      expect(page).to have_css("#party_chat_#{hunt.id} turbo-cable-stream-source[connected]", visible: :all)
      find("[data-testid='chat-pill']").click
      expect(page).to have_css("[data-testid='chat-sheet'].modal-open")
    end

    it "puts a chat photo full screen on the big screen from the remote" do
      create(:message, :with_photo, hunt:, content: "Bonus: snow angel")
      watch_the_big_screen
      take_the_remote
      expect(page).to have_no_css("[data-testid='spotlight-bar']")

      open_chat
      find("[data-testid='chat-media']").click
      expect(page).to have_text("You have the remote, so only you see this button.")
      click_on "Show on big screen"

      expect(page).to have_no_css("[data-testid='media-viewer'][open]")
      expect(page).to have_no_css("[data-testid='chat-sheet'].modal-open")
      expect(page).to have_css("[data-testid='spotlight-bar']", text: /on the big screen/i)
      expect(page).to have_text("Next or Previous also takes the photo down.")
      using_session(:big_screen) do
        expect(page).to have_css("[data-testid='spotlight'] img")
        expect(page).to have_css("[data-testid='spotlight']", text: "Bonus: snow angel")
        expect(page).to have_css("[data-testid='spotlight']", text: /from the party chat/i)
      end

      click_on "Take it down"
      expect(page).to have_no_css("[data-testid='spotlight-bar']")
      using_session(:big_screen) { expect(page).to have_no_css("[data-testid='spotlight']") }
      expect(hunt.reload.spotlight_message_id).to be_nil
    end

    it "offers to take it off the big screen from the same viewer once it is up" do
      create(:message, :with_photo, hunt:)
      take_the_remote
      open_chat
      find("[data-testid='chat-media']").click
      click_on "Show on big screen"
      expect(page).to have_css("[data-testid='spotlight-bar']")

      open_chat
      find("[data-testid='chat-media']").click
      expect(page).to have_button("Take it off the big screen")
      expect(page).to have_no_button("Show on big screen")
      click_on "Take it off the big screen"

      expect(page).to have_no_css("[data-testid='spotlight-bar']")
      expect(hunt.reload.spotlight_message_id).to be_nil
    end

    it "takes the photo down when the remote moves to the next slide" do
      hunt.spotlight!(create(:message, :with_photo, hunt:))
      watch_the_big_screen
      using_session(:big_screen) { expect(page).to have_css("[data-testid='spotlight'] img") }
      take_the_remote

      click_on "Next"

      expect(page).to have_no_css("[data-testid='spotlight-bar']")
      using_session(:big_screen) { expect(page).to have_no_css("[data-testid='spotlight']") }
    end

    it "plays a spotlighted video on a loop, muted while the show is muted" do
      video = create(:message, :with_video, hunt:)
      TranscodeVideoJob.perform_now(video)
      hunt.update!(presentation_muted: true)
      hunt.spotlight!(video.reload)

      watch_the_big_screen
      using_session(:big_screen) do
        expect(page).to have_css("[data-testid='spotlight'] video[loop][playsinline]")
        expect(page).to have_css("[data-testid='spotlight'] [data-playback-state-value='playing']")
        expect(page.evaluate_script("document.querySelector('[data-testid=spotlight] video').muted")).to be(true)
        expect(page).to have_no_button("Tap to enable sound")
      end
    end

    it "drops the spotlight when the organizer removes the message" do
      message = create(:message, :with_photo, hunt:)
      hunt.spotlight!(message)
      watch_the_big_screen
      using_session(:big_screen) { expect(page).to have_css("[data-testid='spotlight'] img") }

      message.remove!

      using_session(:big_screen) { expect(page).to have_no_css("[data-testid='spotlight']") }
    end

    it "shows a 51-character caption in full on a 1080p big screen" do
      hunt.spotlight!(create(:message, :with_photo, hunt:, content: "Snow angel for the bonus round! Sidewalk edition ❄️"))
      emulate_viewport(1920, 1080)

      visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
      expect(page).to have_css("[data-testid='spotlight'] img")

      fit = page.evaluate_script(<<~JS)
        (() => {
          const caption = document.querySelector("[data-testid='spotlight-caption']")
          return {scroll: caption.scrollHeight, client: caption.clientHeight}
        })()
      JS
      expect(fit["scroll"]).to be <= fit["client"]
    end

    it "keeps a long caption to four lines on a 1080p big screen" do
      caption = ("Snow angel on the hill " * 13).first(Message::MAX_CONTENT_LENGTH)
      hunt.spotlight!(create(:message, :with_photo, hunt:, content: caption))
      emulate_viewport(1920, 1080)

      visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
      expect(page).to have_css("[data-testid='spotlight'] img")

      layout = page.evaluate_script(<<~JS)
        (() => {
          const caption = document.querySelector("[data-testid='spotlight-caption']")
          return {
            height: caption.getBoundingClientRect().height,
            lineHeight: parseFloat(getComputedStyle(caption).lineHeight),
            blockTop: caption.parentElement.getBoundingClientRect().top
          }
        })()
      JS
      expect(layout["height"]).to be <= 4 * layout["lineHeight"] + 1
      expect(layout["blockTop"]).to be >= 0
    end

    it "shows a new remote holder what is on the big screen" do
      hunt.spotlight!(create(:message, :with_photo, hunt:, sender_name: "Ada", team:))

      take_the_remote

      expect(page).to have_css("[data-testid='spotlight-bar']", text: "Ada's photo, #{team.name}")
      expect(page).to have_button("Take it down")
    end

    it "shows the button only to whoever holds the remote, following the remote as it moves" do
      create(:message, :with_photo, hunt:)
      visit "/scavenger_hunts/#{hunt.code}/presenter"
      expect(page).to have_css("#presenter_stream[connected]", visible: :all)
      open_chat
      find("[data-testid='chat-media']").click
      expect(page).to have_css("[data-testid='media-viewer'][open] img")
      expect(page).to have_no_button("Show on big screen")
      expect(page).to have_no_text("only you see this button")

      hunt.reload.hand_remote_to!(viewer_id)
      expect(page).to have_button("Show on big screen")
      find("[data-testid='media-viewer-close']").click
      expect(page).to have_no_css("[data-testid='media-viewer'][open]")
    end
  end
end
