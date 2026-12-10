# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Hunts" do
  def queries_for(path)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get path }
    count
  end

  def add_team_with_photos(hunt)
    team = create(:team, hunt:)
    hunt.items.first(2).each do |item|
      team.submissions.find_by(item:).photo.attach(io: Rails.root.join("spec/fixtures/test.jpg").open, filename: "test.jpg")
    end
  end

  it "renders the results with the same number of queries however many teams there are" do
    hunt = create(:hunt)
    add_team_with_photos(hunt)
    path = "/scavenger_hunts/#{hunt.code}/results"
    get path
    few = queries_for(path)

    3.times { add_team_with_photos(hunt) }
    many = queries_for(path)

    expect(response).to have_http_status(:ok)
    expect(many).to eq(few)
  end

  it "shows each team's bonus points beside its final score" do
    hunt = create(:hunt)
    hunt.categories.first.update!(points: 4)
    add_team_with_photos(hunt)
    team = hunt.teams.first
    create(:score_adjustment, team:, points: 5)

    get "/scavenger_hunts/#{hunt.code}/results"

    table = Nokogiri::HTML(response.body).at_css("table")
    expect(table.css("th").map { |th| th.text.strip }).to eq(["", "Name", "Submissions", "Total Score", "Adjustments", "Final Score"])
    expect(table.css("tbody tr").first.css("td").map { |td| td.text.strip }.last(3)).to eq(["8", "+5", "13"])
  end

  it "keeps a single score column without deductions or adjustments" do
    hunt = create(:hunt)
    add_team_with_photos(hunt)

    get "/scavenger_hunts/#{hunt.code}/results"

    headers = Nokogiri::HTML(response.body).at_css("table").css("th").map { |th| th.text.strip }
    expect(headers).to eq(["", "Name", "Submissions", "Score"])
  end

  it "lists every template with a way to preview it and a way to set it up" do
    get "/scavenger_hunts"

    expect(response).to have_http_status(:ok)
    Templater.templates.each do |template|
      expect(response.body).to include(hunt_template_path(template))
      expect(response.body).to include(new_hunt_path(template: template.name))
    end
  end

  it "creates a hunt from a template" do
    post "/scavenger_hunts", params: {hunt: {template: "Neighborhood Navigator", name: "Maple Street"}}

    hunt = Hunt.last
    expect(response).to redirect_to("/scavenger_hunts/#{hunt.code.upcase}")
    expect(hunt.name).to eq("Maple Street")
    expect(hunt.items).not_to be_empty
  end

  it "keeps lead changes quiet unless the organizer turns them on" do
    post "/scavenger_hunts", params: {hunt: {template: "Neighborhood Navigator", name: "Quiet"}}
    expect(Hunt.last.lead_notifications).to be(false)

    post "/scavenger_hunts", params: {hunt: {template: "Neighborhood Navigator", name: "Chatty", lead_notifications: "1"}}
    expect(Hunt.last.lead_notifications).to be(true)
  end

  it "only creates hunts from templates that exist" do
    ["Popular Templates", "Load Hunts", ""].each do |template|
      expect { post "/scavenger_hunts", params: {hunt: {template:}} }.not_to change { [Hunt.count, Templater.templates.size] }
      expect(response).to have_http_status(:not_found)
    end
  end
end
