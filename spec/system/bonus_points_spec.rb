# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Bonus points" do
  let(:hunt) { create(:hunt, owner_id: "host", lock_password: "hunter2", presentation_slide: "bonus") }
  let(:items) { hunt.items.order(:id).to_a }
  let!(:leaders) { create(:team, hunt:, name: "Leaders") }
  let!(:chasers) { create(:team, hunt:, name: "Chasers") }

  before do
    hunt.categories.first.update!(points: 5)
    create(:photo_submission, item: items.first, team: leaders)
    create(:photo_submission, item: items.second, team: leaders)
    create(:photo_submission, item: items.first, team: chasers)
    hunt.update!(presentation_slide: "bonus")
  end

  def open_big_screen
    using_session(:big_screen) do
      visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
      expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    end
  end

  def take_the_remote
    visit "/scavenger_hunts/#{hunt.code}/presenter"
    find("summary", text: "Take the remote").click
    fill_in "Results password", with: "hunter2"
    click_on "Take it"
    expect(page).to have_current_path("/scavenger_hunts/#{hunt.code}/presenter/remote")
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
  end

  def add_bonus(team:, points:, reason: nil)
    select team, from: "Team"
    fill_in "Points", with: points
    fill_in "Reason (optional)", with: reason if reason
    click_on "Add to the big screen"
  end

  it "puts a bonus on the big screen and takes it off again" do
    open_big_screen
    take_the_remote
    expect(page).to have_css("[data-testid='bonus-panel']")

    select "Chasers", from: "Team"
    click_on "+10"
    expect(page).to have_field("Points", with: "10")
    fill_in "Points", with: "3"
    fill_in "Reason (optional)", with: "Best costume"
    click_on "Add to the big screen"

    using_session(:big_screen) do
      expect(page).to have_css("[data-testid='bonus-entry']", text: /Chasers.*Best costume.*\+3/m)
    end
    expect(page).to have_css("[data-testid='bonus-made']", text: /Chasers.*Best costume.*\+3/m)
    expect(page).to have_field("Points", with: "")
    expect(page).to have_field("Reason (optional)", with: "")
    expect(page).not_to have_text(/\d+ points?/)
    expect(chasers.score_adjustments.sole).to have_attributes(points: 3, reason: "Best costume")

    accept_confirm("Remove +3 for Chasers from every screen?") do
      within("[data-testid='bonus-made']", text: "Chasers") { click_on "Remove" }
    end

    using_session(:big_screen) do
      expect(page).to have_no_css("[data-testid='bonus-entry']")
      expect(page).to have_css("[data-testid='bonus']", text: "Any bonus points will appear here")
    end
    expect(page).to have_no_css("[data-testid='bonus-made']")
    expect(ScoreAdjustment.count).to eq(0)
  end

  it "keeps a half-typed bonus when the show refreshes" do
    take_the_remote

    select "Chasers", from: "Team"
    fill_in "Points", with: "7"
    fill_in "Reason (optional)", with: "Tidiest base"
    find("body").click
    hunt.reload.broadcast_presentation_update
    sleep 0.5

    expect(page).to have_select("Team", selected: "Chasers")
    expect(page).to have_field("Points", with: "7")
    expect(page).to have_field("Reason (optional)", with: "Tidiest base")
  end

  it "fits sixteen bonuses with long names and reasons on the big screen" do
    long_team = create(:team, hunt:, name: "The Extraordinarily Long Named Otters")
    teams = [leaders, chasers, long_team]
    16.times do |i|
      create(:score_adjustment, team: teams[i % 3], points: i.even? ? i + 1 : -(i + 1), reason: (i % 4).zero? ? "x" * 60 : "Helped another team")
    end
    emulate_viewport(1280, 720)

    visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
    expect(page).to have_css("[data-testid='bonus-entry']", count: 16)
    sleep 0.6

    layout = page.evaluate_script(<<~JS)
      (() => {
        const entries = [...document.querySelectorAll("[data-testid='bonus-entry']")]
        const texts = entries.flatMap((entry) => [...entry.querySelectorAll("p")])
        return {
          lowest: Math.max(...entries.map((entry) => entry.getBoundingClientRect().bottom)),
          rightmost: Math.max(...entries.map((entry) => entry.getBoundingClientRect().right)),
          height: innerHeight,
          width: innerWidth,
          scrolls: document.documentElement.scrollHeight > innerHeight + 1,
          spills: texts.some((text) => text.scrollWidth > text.clientWidth + 1 && getComputedStyle(text).textOverflow !== "ellipsis")
        }
      })()
    JS
    expect(layout["lowest"]).to be <= layout["height"]
    expect(layout["rightmost"]).to be <= layout["width"]
    expect(layout["scrolls"]).to be(false)
    expect(layout["spills"]).to be(false)
  end

  it "fits sixteen bonuses beside the big screen chat" do
    Flipper.enable(:chat)
    hunt.update!(screen_chat: "all")
    teams = [leaders, chasers]
    16.times do |i|
      create(:score_adjustment, team: teams[i % 2], points: i + 1, reason: i.even? ? "Helped another team" : nil)
    end
    emulate_viewport(1280, 720)

    visit "/scavenger_hunts/#{hunt.code}/presenter?screen=big"
    expect(page).to have_css("[data-testid='screen-chat']")
    expect(page).to have_css("[data-testid='bonus-entry']", count: 16)
    sleep 0.6

    layout = page.evaluate_script(<<~JS)
      (() => {
        const boxes = [...document.querySelectorAll("[data-testid='bonus-entry']")].map((entry) => entry.getBoundingClientRect())
        const stage = document.querySelector("#current_slide").getBoundingClientRect()
        const footer = document.querySelector("[data-fit-footer]")
        return {
          lowest: Math.max(...boxes.map((box) => box.bottom)),
          rightmost: Math.max(...boxes.map((box) => box.right)),
          floor: Math.min(stage.bottom, footer ? footer.getBoundingClientRect().top : Infinity),
          chatLeft: document.querySelector("[data-testid='screen-chat']").getBoundingClientRect().left
        }
      })()
    JS
    expect(layout["lowest"]).to be <= layout["floor"]
    expect(layout["rightmost"]).to be <= layout["chatLeft"]
  end

  it "posts to the team whose name was picked after another team joins" do
    take_the_remote
    expect(page).to have_select("Team", with_options: ["Chasers", "Leaders"])

    create(:team, hunt:, name: "Aardvarks")
    hunt.reload.broadcast_presentation_update
    expect(page).to have_select("Team", with_options: ["Aardvarks", "Chasers", "Leaders"])

    add_bonus(team: "Chasers", points: "4")

    expect(page).to have_css("[data-testid='bonus-made']", text: /Chasers.*\+4/m)
    expect(chasers.score_adjustments.pluck(:points)).to eq([4])
  end

  it "makes the organizer pick a team before adding" do
    take_the_remote

    expect(page).to have_select("Team", selected: "Choose a team")
    fill_in "Points", with: "5"
    click_on "Add to the big screen"

    expect(find_field("Team").evaluate_script("this.validity.valueMissing")).to be(true)
    expect(ScoreAdjustment.count).to eq(0)
  end

  it "offers a keyboard with a minus sign for penalties" do
    take_the_remote

    points = find_field("Points")
    expect(points[:type]).to eq("number")
    expect(points[:inputmode]).to be_blank
  end

  it "explains why it won't add zero points" do
    take_the_remote

    add_bonus(team: "Leaders", points: "0")

    expect(page).to have_css("[data-testid='bonus-error']", text: "Points must be other than 0")
    expect(ScoreAdjustment.count).to eq(0)
  end

  it "lets the organizer correct the scores in front of everyone after the reveal" do
    open_big_screen
    take_the_remote

    click_on "Next"
    expect(page).to have_css("[data-testid='current-item']", text: "Winner reveal")
    click_on "Reveal the winners"
    within("[data-testid='reveal-sheet']") { click_on "Reveal now" }
    using_session(:big_screen) do
      expect(page).to have_css("[data-testid='winner-name']", text: "Leaders")
    end

    click_on "Previous"
    expect(page).to have_css("[data-testid='bonus-panel']")
    add_bonus(team: "Chasers", points: "10", reason: "Found the golden egg")
    using_session(:big_screen) do
      expect(page).to have_css("[data-testid='bonus-entry']", text: /Chasers.*Found the golden egg.*\+10/m)
    end

    click_on "Next"
    using_session(:big_screen) do
      expect(page).to have_css("[data-testid='winner-name']", text: "Chasers")
    end

    visit "/scavenger_hunts/#{hunt.code}/results"
    expect(page.all("tbody tr").first).to have_text("Chasers")
  end
end
