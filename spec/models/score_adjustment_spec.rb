# frozen_string_literal: true

require "rails_helper"

RSpec.describe ScoreAdjustment do
  let(:hunt) { create(:hunt) }
  let(:team) { create(:team, hunt:) }

  it "accepts a signed whole number and an optional reason" do
    expect(build(:score_adjustment, team:, points: -3, reason: nil)).to be_valid
  end

  it "rejects zero, fractions, text and numbers outside -999..999" do
    [0, 2.5, "abc", "", nil, 1000, -1000, 99_999_999_999].each do |points|
      expect(build(:score_adjustment, team:, points:)).not_to be_valid, "accepted #{points.inspect}"
    end
  end

  it "strips the reason, stores blank as nil and caps it at 60 characters" do
    expect(create(:score_adjustment, team:, reason: "  Best costume ").reason).to eq("Best costume")
    expect(create(:score_adjustment, team:, reason: "   ").reason).to be_nil
    expect(build(:score_adjustment, team:, reason: "x" * 60)).to be_valid
    expect(build(:score_adjustment, team:, reason: "x" * 61)).not_to be_valid
  end

  it "formats points with a sign" do
    expect(build(:score_adjustment, points: 10).signed_points).to eq("+10")
    expect(build(:score_adjustment, points: -5).signed_points).to eq("−5")
    expect(described_class.signed(0)).to eq("0")
  end

  it "refreshes the presenter and the team's score when added or removed", :test_queue_adapter do
    team
    allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

    adjustment = create(:score_adjustment, team:, points: 4)
    adjustment.destroy!

    expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with(hunt.presenter_stream).twice
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(team, hash_including(partial: "teams/score")).twice
    expect(LeadChangeJob).not_to have_been_enqueued
  end
end
