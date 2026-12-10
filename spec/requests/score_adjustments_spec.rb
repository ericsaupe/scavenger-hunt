# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Score adjustments" do
  let(:hunt) { create(:hunt, owner_id: "owner", remote_holder_id: "owner") }
  let(:team) { create(:team, hunt:) }
  let(:path) { "/scavenger_hunts/#{hunt.code}/score_adjustments" }

  before do
    cookies[:user_id] = "owner"
    allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to)
  end

  def add(team_id: team.id, points: 10, reason: "Best costume")
    post path, params: {score_adjustment: {team_id:, points:, reason:}}, as: :json
  end

  describe "POST /score_adjustments" do
    it "adds the bonus and refreshes every screen" do
      add

      expect(response).to have_http_status(:created)
      adjustment = team.score_adjustments.sole
      expect(adjustment).to have_attributes(points: 10, reason: "Best costume")
      expect(response.parsed_body).to eq("id" => adjustment.id)
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with(hunt.presenter_stream)
    end

    it "refuses anyone without the remote" do
      cookies[:user_id] = "viewer"

      add

      expect(response).to have_http_status(:forbidden)
      expect(ScoreAdjustment.count).to eq(0)
    end

    it "explains points it cannot use" do
      ["abc", "2.5", "99999999999", "", 0].each do |points|
        add(points:)

        expect(response).to have_http_status(:unprocessable_content), "accepted #{points.inspect}"
        expect(response.parsed_body["errors"]).to be_present
      end
      expect(ScoreAdjustment.count).to eq(0)
    end

    it "only adjusts teams in this hunt" do
      other_team = create(:team)

      [other_team.id, 0].each do |team_id|
        add(team_id:)

        expect(response).to have_http_status(:not_found)
      end
      expect(ScoreAdjustment.count).to eq(0)
    end

    it "stays open while the finale is sealed and after the winners are revealed" do
      hunt.update!(lock_password: "hunter2")

      add
      expect(response).to have_http_status(:created)

      hunt.reveal_results!
      add(points: -3)
      expect(response).to have_http_status(:created)

      expect(team.score_adjustments.pluck(:points)).to contain_exactly(10, -3)
    end
  end

  describe "DELETE /score_adjustments/:id" do
    let!(:adjustment) { create(:score_adjustment, team:, points: 10) }

    it "removes the bonus, and a second tap finds nothing to remove" do
      delete "#{path}/#{adjustment.id}", as: :json

      expect(response).to have_http_status(:no_content)
      expect(ScoreAdjustment.exists?(adjustment.id)).to be(false)

      delete "#{path}/#{adjustment.id}", as: :json

      expect(response).to have_http_status(:not_found)
    end

    it "refuses anyone without the remote" do
      cookies[:user_id] = "viewer"

      delete "#{path}/#{adjustment.id}", as: :json

      expect(response).to have_http_status(:forbidden)
      expect(ScoreAdjustment.exists?(adjustment.id)).to be(true)
    end

    it "leaves other hunts' bonuses alone" do
      elsewhere = create(:score_adjustment)

      delete "#{path}/#{elsewhere.id}", as: :json

      expect(response).to have_http_status(:not_found)
      expect(ScoreAdjustment.exists?(elsewhere.id)).to be(true)
    end
  end
end
