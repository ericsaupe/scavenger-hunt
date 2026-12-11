# frozen_string_literal: true

FactoryBot.define do
  factory :message do
    hunt
    user_id { SecureRandom.uuid }
    sender_name { Faker::Name.first_name }
    content { Faker::Lorem.sentence }

    trait :with_photo do
      after :build do |message|
        message.media.attach(io: Rails.root.join("spec/fixtures/test.jpg").open, filename: "test.jpg")
      end
    end

    trait :with_video do
      after :build do |message|
        message.media.attach(io: Rails.root.join("spec/fixtures/video.mp4").open, filename: "video.mp4")
      end
    end
  end
end
