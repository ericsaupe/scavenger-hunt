# frozen_string_literal: true

FactoryBot.define do
  factory :score_adjustment do
    team
    points { 5 }
  end
end
