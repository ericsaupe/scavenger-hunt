# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Hunts" do
  context "creating a hunt" do
    it "shows what is on a list before setting it up" do
      visit hunts_path
      within("[data-testid='template']", text: "Christmas Light Spectacle") { click_on "See the list" }
      expect(page).to have_current_path("/scavenger_hunts/lists/christmas-light-spectacle")
      expect(page).to have_text("Icicle Lights")
      expect(page).to have_text("Challenges - Hard")
      expect(page).not_to have_text(/victory/i)
      click_on "Use this list", match: :first
      expect(page).to have_current_path(new_hunt_path(template: "Christmas Light Spectacle"))
      expect(page).to have_field("Hunt name", with: "Christmas Light Spectacle")
    end

    it "creates a new hunt" do
      visit "/"
      click_on "Start a hunt", match: :first
      expect(page).to have_current_path(hunts_path)
      within(first("[data-testid='template']")) { click_on "Use this list" }
      fill_in("Hunt name", with: "My Fun Scavenger Hunt")
      find("input#hunt_starts_at", visible: false).execute_script("this.value = '2030-01-01 12:00'")
      find("input#hunt_ends_at", visible: false).execute_script("this.value = '2030-02-01 12:00'")
      click_on "Create hunt"
      expect(page).to have_text("My Fun Scavenger Hunt")
      expect(page).to have_text("Pick your team")
      expect(page).to have_text("Print list")
    end

    it "supports locking" do
      visit "/"
      click_on "Start a hunt", match: :first
      expect(page).to have_current_path(hunts_path)
      within(first("[data-testid='template']")) { click_on "Use this list" }
      fill_in("Hunt name", with: "My Fun Scavenger Hunt")
      find("input#hunt_starts_at", visible: false).execute_script("this.value = '2030-01-01 12:00'")
      find("input#hunt_ends_at", visible: false).execute_script("this.value = '2030-02-01 12:00'")
      find("input#hunt_lock_results", visible: false).execute_script("this.checked = true")
      fill_in("Results password", with: "hunter2")
      click_on "Create hunt"
      expect(page).to have_text("My Fun Scavenger Hunt")
      expect(page).to have_text("Pick your team")
      expect(page).to have_text("Print list")
      hunt = Hunt.last
      expect(hunt.lock_results).to be_truthy
      expect(hunt.lock_password).to be_present
    end

    it "turns on lead-change notifications when creating a hunt" do
      visit new_hunt_path(template: "Christmas Light Spectacle")
      expect(page).to have_unchecked_field("hunt_lead_notifications", visible: :all)
      find("label[for='hunt_lead_notifications']").click
      click_on "Create hunt"

      expect(page).to have_text("Pick your team")
      expect(Hunt.last.lead_notifications).to be(true)
    end
  end

  context "with a hunt started" do
    let(:hunt) { create(:hunt) }
    let(:team) { create(:team, hunt:) }

    it "creates a team" do
      visit "/scavenger_hunts/#{hunt.code.upcase}"
      fill_in "Or start a new team", with: "Test"
      click_on "Join the hunt"
      expect(page).to have_text("Test")
      expect(page).to have_text("Tap an item to take a photo or a video up to 60 seconds.")
    end

    it "requires a name to start a team" do
      visit "/scavenger_hunts/#{hunt.code.upcase}"
      click_on "Join the hunt"
      expect(page).to have_text("Please select a team or enter a team name")
    end

    it "joins a team" do
      team_name = team.name
      visit "/scavenger_hunts/#{hunt.code.upcase}"
      choose(team_name)
      click_on "Join the hunt"
      expect(page).to have_text(team_name)
      expect(page).to have_text("Tap an item to take a photo or a video up to 60 seconds.")
    end

    it "crosses off an item" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      attach_file(Rails.root.join("spec/fixtures/test.jpg")) do
        find(:button, text: hunt.items.first.name).click
        click_on "Choose from your photos"
      end
      expect(page).to have_css("li[data-found]")
    end

    it "supports video" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      page.execute_script(%(Object.defineProperty(HTMLMediaElement.prototype, "duration", { get: () => 5 })))
      attach_file(Rails.root.join("spec/fixtures/video.mp4")) do
        find(:button, text: hunt.items.first.name).click
        click_on "Choose from your photos"
      end
      expect(page).to have_css("li[data-found]")
    end

    it "changes the image" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      attach_file(Rails.root.join("spec/fixtures/test.jpg")) do
        find(:button, text: hunt.items.first.name).click
        click_on "Choose from your photos"
      end
      expect(page).to have_css("li[data-found]")

      find("[data-testid='preview']", text: hunt.items.first.name).click
      expect(page).to have_button("Retake")
      attach_file(Rails.root.join("spec/fixtures/test.jpg")) do
        find(:button, text: "Retake").click
        click_on "Choose from your photos"
      end
      expect(page).to have_css("li[data-found]")
    end

    it "offers the camera for a photo, the camera for a video, or the saved photos" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      first, second = hunt.items.first(2)
      field = "submission_#{team.submissions.find_by(item: first).id}_photo"
      page.execute_script(<<~JS)
        window.originalFileClick = HTMLInputElement.prototype.click
        HTMLInputElement.prototype.click = function () { window.clickedField = this.id }
      JS

      find(:button, text: first.name).click
      expect(page).to have_css("[data-testid='capture-sheet'][open]", text: first.name)
      expect(page).not_to have_css("input[type=file][multiple]", visible: false)

      click_on "Take a photo"
      expect(page).not_to have_css("[data-testid='capture-sheet'][open]")
      expect(page).to have_css("##{field}[accept='image/*'][capture='environment']", visible: false)
      expect(page.evaluate_script("window.clickedField")).to eq(field)

      find(:button, text: first.name).click
      click_on "Record a video"
      expect(page).to have_css("##{field}[accept='video/*'][capture='environment']", visible: false)

      page.execute_script("HTMLInputElement.prototype.click = window.originalFileClick")
      attach_file(Rails.root.join("spec/fixtures/test.jpg")) do
        find(:button, text: first.name).click
        click_on "Choose from your photos"
      end
      expect(page).to have_css("##{field}[accept='#{Submission::LIBRARY_TYPES.join(",")}']:not([capture])", visible: false)
      expect(page).to have_css("li[data-found]", text: first.name)
      expect(page).to have_button(second.name)
    end

    it "keeps a photo taken with the camera when the page comes back to the foreground" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      item = hunt.items.first
      field = "submission_#{team.submissions.find_by(item:).id}_photo"
      page.execute_script("HTMLInputElement.prototype.click = function () {}")

      find(:button, text: item.name).click
      click_on "Take a photo"
      expect(page).to have_css("li[data-capturing]", visible: :all)

      page.execute_script("window.visitCount = 0; document.addEventListener('turbo:visit', () => { window.visitCount += 1; document.documentElement.dataset.visits = window.visitCount })")
      page.execute_script("document.dispatchEvent(new Event('visibilitychange'))")
      attach_file(field, Rails.root.join("spec/fixtures/test.jpg"), make_visible: true)

      expect(page).to have_css("li[data-found]", text: item.name)
      expect(page).not_to have_css("li[data-capturing]", visible: :all)
      expect(page).to have_css("html[data-visits='1']", wait: 5)
    end

    it "holds the refresh while the page is still hidden behind the camera" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      page.execute_script("HTMLInputElement.prototype.click = function () {}")
      page.execute_script("window.visitCount = 0; document.addEventListener('turbo:visit', () => { window.visitCount += 1 })")

      find(:button, text: hunt.items.first.name).click
      click_on "Take a photo"
      page.execute_script("Object.defineProperty(document, 'visibilityState', { get: () => 'hidden', configurable: true }); document.dispatchEvent(new Event('visibilitychange'))")
      sleep 4
      expect(page).to have_css("li[data-capturing]", visible: :all)
      expect(page.evaluate_script("window.visitCount")).to eq(0)

      page.execute_script("Object.defineProperty(document, 'visibilityState', { get: () => 'visible', configurable: true }); document.dispatchEvent(new Event('visibilitychange'))")
      expect(page).not_to have_css("li[data-capturing]", visible: :all, wait: 6)
      expect(page.evaluate_script("window.visitCount")).to eq(1)
    end

    it "refreshes again once a cancelled capture has had its chance" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      page.execute_script("HTMLInputElement.prototype.click = function () {}")
      page.execute_script("window.visitCount = 0; document.addEventListener('turbo:visit', () => { window.visitCount += 1 })")

      find(:button, text: hunt.items.first.name).click
      click_on "Take a photo"
      page.execute_script("document.dispatchEvent(new Event('visibilitychange'))")
      expect(page.evaluate_script("window.visitCount")).to eq(0)

      expect(page).not_to have_css("li[data-capturing]", visible: :all, wait: 6)
      expect(page.evaluate_script("window.visitCount")).to eq(1)
    end

    it "says why a tap does nothing before the hunt starts or after it ends" do
      hunt.update!(starts_at: 1.hour.from_now, ends_at: 2.hours.from_now)
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      find(:button, text: hunt.items.first.name).click
      expect(page).to have_text("The hunt hasn't started yet")
      expect(page).not_to have_css("[data-testid='capture-sheet'][open]")

      hunt.update!(starts_at: 2.hours.ago, ends_at: 1.hour.ago)
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      find(:button, text: hunt.items.first.name).click
      expect(page).to have_text("The hunt is over, so no more photos")
      expect(page).not_to have_css("[data-testid='capture-sheet'][open]")
    end

    it "closes the modal" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      attach_file(Rails.root.join("spec/fixtures/test.jpg")) do
        find(:button, text: hunt.items.first.name).click
        click_on "Choose from your photos"
      end
      expect(page).to have_css("li[data-found]")

      find("[data-testid='preview']", text: hunt.items.first.name).click
      expect(page).to have_button("Done")
      click_on "Done"
      expect(page).not_to have_button("Done")
    end

    it "updates the score" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
      expect(page).to have_css("#team_#{team.id}", exact_text: "0")
      item = hunt.items.first
      points = item.category.points
      attach_file(Rails.root.join("spec/fixtures/test.jpg")) do
        find(:button, text: item.name).click
        click_on "Choose from your photos"
      end
      expect(page).to have_css("#team_#{team.id}", exact_text: points.to_s)
    end

    it "prints" do
      visit "/scavenger_hunts/#{hunt.code.upcase}/print"
      expect(page).to have_text("Code: #{hunt.code.upcase}")
      expect(page).to have_css(".qr-code")
    end

    it "prints a long list on one page" do
      27.times { |i| create(:item, category: hunt.categories.first, name: "Thing #{i + 1}") }
      visit "/scavenger_hunts/#{hunt.code.upcase}/print"
      expect(page).to have_css("li", count: 30)
      pdf = Base64.decode64(page.driver.browser.print_page)
      expect(pdf[%r{/Count (\d+)}, 1].to_i).to eq(1)
    end

    context "when remembering" do
      it "remembers past hunts" do
        visit "/scavenger_hunts/#{hunt.code.upcase}"
        visit "/scavenger_hunts/join"
        click_on hunt.name
        expect(page).to have_text("Pick your team")

        second_hunt = create(:hunt)
        visit "/scavenger_hunts/#{second_hunt.code.upcase}"
        visit "/scavenger_hunts/join"
        click_on second_hunt.name
        expect(page).to have_text("Pick your team")
      end

      it "takes you straight back to your team's checklist" do
        visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
        visit "/scavenger_hunts/#{hunt.code.upcase}"
        visit "/scavenger_hunts/join"
        click_on "#{team.name} - #{hunt.name}"
        expect(page).to have_current_path("/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}")
        expect(page).to have_text("Tap an item to take a photo or a video up to 60 seconds.")
      end
    end
  end

  context "timers" do
    let(:hunt) { create(:hunt) }
    let(:team) { create(:team, hunt:) }

    describe "when starting" do
      before do
        hunt.update(starts_at: 1.hour.from_now)
      end

      it "shows the timer" do
        visit "/scavenger_hunts/#{hunt.code.upcase}"
        expect(page).to have_text("Starts in")
      end

      it "does not show the view results button" do
        visit "/scavenger_hunts/#{hunt.code.upcase}"
        expect(page).not_to have_text("View results")
      end
    end

    describe "when in progress" do
      before do
        hunt.update(ends_at: 1.hour.from_now)
      end

      it "shows the timer" do
        visit "/scavenger_hunts/#{hunt.code.upcase}"
        expect(page).to have_text("Ends in")
      end

      it "does not show the view results button" do
        visit "/scavenger_hunts/#{hunt.code.upcase}"
        expect(page).not_to have_text("View results")
      end
    end

    describe "when the end passes while the checklist is open" do
      it "swaps the photo instructions for the closing line without a reload" do
        hunt.update(ends_at: 3.seconds.from_now)
        visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
        expect(page).to have_text("Ends in")
        expect(page).to have_text("Tap an item to take a photo")
        expect(page).not_to have_text("The hunt is over.")

        expect(page).to have_text("Hunt over. No more submissions.", wait: 6)
        expect(page).to have_text("The hunt is over.")
        expect(page).not_to have_text("Tap an item to take a photo")
      end
    end

    describe "when the end passes while the hunt page is open" do
      it "takes the new team field away without a reload" do
        hunt.update(ends_at: 3.seconds.from_now)
        visit "/scavenger_hunts/#{hunt.code.upcase}"
        expect(page).to have_field("Or start a new team")

        expect(page).to have_text("Hunt over. No more submissions.", wait: 6)
        expect(page).not_to have_field("Or start a new team")
      end
    end

    describe "when ended" do
      before do
        hunt.update(ends_at: 1.hour.ago)
      end

      it "shows the timer" do
        visit "/scavenger_hunts/#{hunt.code.upcase}"
        expect(page).to have_text("Hunt over. No more submissions.")
      end

      it "shows the view results button" do
        visit "/scavenger_hunts/#{hunt.code.upcase}"
        expect(page).to have_text("View results")
      end

      it "tells the team the hunt is over instead of how to take photos" do
        visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
        expect(page).to have_text("The hunt is over.")
        expect(page).not_to have_text("Tap an item to take a photo")
      end

      it "keeps the progress text and the timer pill on one line each on a phone" do
        30.times { |i| create(:item, category: hunt.categories.first, name: "Thing #{i + 1}") }
        emulate_viewport(390, 844)
        visit "/scavenger_hunts/#{hunt.code.upcase}/teams/#{team.id}"
        expect(page).to have_text("0 of 33 found")
        expect(page).to have_text("Hunt over. No more submissions.")

        lines = page.evaluate_script(<<~JS)
          ["[data-checklist-target='progress']", "[data-timer-target='countdown']"].map((selector) => {
            const element = document.querySelector(selector)
            return Math.round(element.getBoundingClientRect().height / parseFloat(getComputedStyle(element).lineHeight))
          })
        JS
        expect(lines).to eq([1, 1])
      end
    end
  end

  context "results" do
    it "unlocks with the correct password" do
      hunt = create(:hunt, lock_password: "password", lock_results: true)
      visit "/scavenger_hunts/#{hunt.code.upcase}/results"
      expect(page).to have_text("Results are not yet available!")
      fill_in "Password", with: "password"
      click_on "Unlock results"
      expect(page).to have_text("Let's see how everyone did!")
    end

    it "shows an error with an incorrect password" do
      hunt = create(:hunt, lock_password: "password", lock_results: true)
      visit "/scavenger_hunts/#{hunt.code.upcase}/results"
      expect(page).to have_text("Results are not yet available!")
      fill_in "Password", with: "wrong"
      click_on "Unlock results"
      expect(page).to have_text("Incorrect password")
    end
  end
end
