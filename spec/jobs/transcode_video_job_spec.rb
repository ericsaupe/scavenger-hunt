# frozen_string_literal: true

require "rails_helper"

RSpec.describe TranscodeVideoJob, :test_queue_adapter do
  include Rails.application.routes.url_helpers
  include ActiveJob::TestHelper

  let(:submission) { create(:video_submission) }
  let(:log) { Tempfile.new("ffmpeg", Rails.root.join("tmp")) }

  around do |example|
    ENV["FAKE_FFMPEG_LOG"] = log.path
    example.run
  ensure
    ENV.delete("FAKE_FFMPEG_LOG")
    ENV.delete("FAKE_FFMPEG_FAIL")
    ENV.delete("FAKE_FFPROBE_PLAYBACK_DURATION")
    log.close!
  end

  def ffmpeg_calls
    log.rewind
    log.readlines.map { |line| line.chomp.split("\t") }
  end

  it "converts the original to a playable MP4 and attaches it alongside the original" do
    described_class.perform_now(submission)

    conversion = ffmpeg_calls.find { |args| args.last.end_with?("/playback.mp4") }
    original = conversion[conversion.index("-i") + 1]
    expect(original).to end_with(".mp4")
    expect(conversion).to eq(VideoTranscoder.new(original, conversion.last).command.drop(VideoTranscoder::NICE.size + 1))
    expect(conversion).to include("-t", "61", "-c:v", "libx264", "-movflags", "+faststart")
    expect(submission.reload.playback).to be_attached
    expect(submission.playback.blob).to have_attributes(filename: have_attributes(to_s: "playback.mp4"), content_type: "video/mp4", byte_size: Rails.root.join("spec/fixtures/video.mp4").size)
    expect(submission.photo.blob.filename.to_s).to eq("video.mp4")
    expect(submission.media_url).to eq(rails_blob_path(submission.playback))
  end

  it "draws the poster at both sizes so no request has to" do
    described_class.perform_now(submission)

    preview_image = submission.photo.blob.preview_image
    expect(preview_image).to be_attached
    expect(ActiveStorage::VariantRecord.where(blob: preview_image.blob).count).to eq(2)
    expect(ffmpeg_calls.count { |args| args.include?("image2") }).to eq(1)
    expect(submission.poster_url(:small)).to start_with("/rails/active_storage/representations/redirect/")
  end

  it "re-renders the team's checklist row once the playable version is ready" do
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

    described_class.perform_now(submission)

    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with("submissions_#{submission.team_id}", hash_including(target: submission)).at_least(:once)
  end

  it "broadcasts the chat bubble again once a message video can play" do
    message = create(:message, :with_video)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

    described_class.perform_now(message)

    expect(message.reload.playback).to be_attached
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(message.hunt.chat_stream, hash_including(target: message)).at_least(:once)
  end

  it "reports a failed conversion, leaves the original in use and stops the row saying processing" do
    ENV["FAKE_FFMPEG_FAIL"] = "1"
    allow(Rails.error).to receive(:report)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

    described_class.perform_now(submission)

    expect(Rails.error).to have_received(:report).with(an_instance_of(VideoTranscoder::Error), handled: true, context: {record: submission.to_global_id.to_s})
    expect(submission.reload.playback).not_to be_attached
    expect(submission.media_url).to eq(rails_blob_path(submission.photo))
    expect(submission.poster_url).to be_nil
    expect(submission).not_to be_processing_video
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with("submissions_#{submission.team_id}", hash_including(target: submission)).at_least(:once)
  end

  it "measures a clip whose length the probe could not read and keeps it when it fits", ffprobe_duration: "none" do
    ENV["FAKE_FFPROBE_PLAYBACK_DURATION"] = "60.0"

    described_class.perform_now(submission)

    expect(submission.reload.playback).to be_attached
    expect(ffmpeg_calls.find { |args| args.last.end_with?("/playback.mp4") }).to include("-t", "61")
  end

  it "takes back a clip whose length the probe could not read when it runs past the limit", ffprobe_duration: "none" do
    ENV["FAKE_FFPROBE_PLAYBACK_DURATION"] = "60.5"
    allow(Turbo::StreamsChannel).to receive(:broadcast_append_to)

    described_class.perform_now(submission)

    expect(submission.reload.photo).not_to be_attached
    expect(submission.playback).not_to be_attached
    expect(Turbo::StreamsChannel).to have_received(:broadcast_append_to).with("submissions_#{submission.team_id}",
      hash_including(locals: {message: "Videos must be 60 seconds or shorter. Try a shorter clip."}))
  end

  it "restricts the poster frame to plain video files too" do
    described_class.perform_now(submission)

    poster = ffmpeg_calls.find { |args| args.include?("image2") }
    expect(poster.first(6)).to eq([*VideoTranscoder::INPUT_OPTIONS, "-threads", "1"])
    expect(poster.last(3)).to eq(["-threads", "1", "-"])
    expect(ffmpeg_calls.find { |args| args.last.end_with?("/playback.mp4") }).not_to include("nice")
  end

  it "probes every upload and takes back a video longer than sixty seconds", ffprobe_duration: 61 do
    allow(Turbo::StreamsChannel).to receive(:broadcast_append_to)
    submission.photo.blob.update!(metadata: {analyzed: true, duration: 1})
    blob = submission.photo.blob

    expect { described_class.perform_now(submission) }.to have_enqueued_job(LeadChangeJob).with(submission.hunt)

    expect(submission.reload.photo).not_to be_attached
    expect(ActiveStorage::Blob.exists?(blob.id)).to be(false)
    expect(ffmpeg_calls).to be_empty
    expect(Turbo::StreamsChannel).to have_received(:broadcast_append_to).with("submissions_#{submission.team_id}",
      target: "flash", partial: "banners/banner", locals: {message: "Videos must be 60 seconds or shorter. Try a shorter clip."})
  end

  it "takes back a video whose upload did not match its checksum" do
    allow(Turbo::StreamsChannel).to receive(:broadcast_append_to)
    blob = ActiveStorage::Blob.create_before_direct_upload!(filename: "clip.mp4", content_type: "video/mp4", byte_size: 1.megabyte, checksum: "abc")
    blob.service.upload(blob.key, Rails.root.join("spec/fixtures/video.mp4").open)
    submission.photo.attach(blob)

    described_class.perform_now(submission)

    expect(submission.reload.photo).not_to be_attached
    expect(Turbo::StreamsChannel).to have_received(:broadcast_append_to).with("submissions_#{submission.team_id}",
      hash_including(locals: {message: "The video didn't upload completely. Please try again."}))
  end

  it "drops a conversion whose clip was retaken while it ran" do
    retake = Rails.root.join("spec/fixtures/test.jpg")
    allow(VideoTranscoder).to receive(:transcode).and_wrap_original do |original, *args|
      Submission.find(submission.id).photo.attach(io: retake.open, filename: "retake.jpg")
      original.call(*args)
    end

    described_class.perform_now(submission)

    expect(submission.reload.playback).not_to be_attached
    expect(submission.photo.blob.filename.to_s).to eq("retake.jpg")
  end

  describe "with a chat video removed while it runs" do
    let(:message) { create(:message, :with_video) }
    let(:broadcasts) { [] }

    before do
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to) do |_stream, options|
        broadcasts << (options[:locals][:message].removed? ? :removed : :shown)
      end
      allow(Rails.error).to receive(:report)
    end

    it "does nothing for a message removed before it starts" do
      message.remove!

      described_class.perform_now(Message.find(message.id))

      expect(ffmpeg_calls).to be_empty
      expect(message.reload.playback).not_to be_attached
    end

    it "attaches no playable copy to a message removed during the conversion" do
      allow(VideoTranscoder).to receive(:transcode).and_wrap_original do |original, *args|
        Message.find(message.id).remove!
        original.call(*args)
      end

      described_class.perform_now(message)

      expect(message.reload.playback).not_to be_attached
      expect(message.media).not_to be_attached
      expect(Rails.error).not_to have_received(:report)
      expect(broadcasts.drop_while { it == :shown }).to eq([:removed])
    end

    it "exits quietly when the removed message's file is already gone" do
      allow(VideoTranscoder).to receive(:transcode) do
        perform_enqueued_jobs { Message.find(message.id).remove! }
        raise ActiveStorage::FileNotFoundError
      end

      described_class.perform_now(message)

      expect(Rails.error).not_to have_received(:report)
      expect(broadcasts.drop_while { it == :shown }).to eq([:removed])
    end
  end

  it "does nothing while transcoding is switched off", :video_transcoding_off do
    described_class.perform_now(submission)

    expect(ffmpeg_calls).to be_empty
    expect(submission.reload.playback).not_to be_attached
  end

  it "leaves photos and already converted videos alone" do
    photo = create(:photo_submission)
    submission.playback.attach(io: Rails.root.join("spec/fixtures/video.mp4").open, filename: "playback.mp4", content_type: "video/mp4")

    described_class.perform_now(photo)
    described_class.perform_now(submission)

    expect(ffmpeg_calls).to be_empty
    expect(photo.reload.playback).not_to be_attached
  end

  describe "sharing the conversion slot with chat videos" do
    def waiting_transcode(priority)
      GoodJob::Job.create!(active_job_id: SecureRandom.uuid, job_class: described_class.name, queue_name: "default", priority:, labels: ["transcode_video"], scheduled_at: 5.seconds.from_now)
    end

    def perform_on_worker(record)
      job = described_class.new(record)
      allow(GoodJob::CurrentThread).to receive(:active_job_id).and_return(job.job_id)
      job.perform_now
    end

    it "queues a chat video behind the team's photos and videos" do
      expect { create(:message, :with_video) }.to have_enqueued_job(described_class).at_priority(described_class::CHAT_PRIORITY)
      expect(described_class::CHAT_PRIORITY).to be > GoodJob::Job::DEFAULT_PRIORITY

      submission
      transcode = enqueued_jobs.find { it[:job] == described_class && it[:args] == [{"_aj_globalid" => submission.to_global_id.to_s}] }
      expect(transcode).to include(priority: nil)
    end

    it "waits while a team's video is waiting for the slot, and keeps its place behind it" do
      message = create(:message, :with_video)
      waiting_transcode(GoodJob::Job::DEFAULT_PRIORITY)

      expect { perform_on_worker(message) }.to have_enqueued_job(described_class).with(message).at_priority(described_class::CHAT_PRIORITY)

      expect(ffmpeg_calls).to be_empty
      expect(message.reload.playback).not_to be_attached
    end

    it "converts a chat video when no team video is waiting" do
      message = create(:message, :with_video)
      waiting_transcode(described_class::CHAT_PRIORITY)

      perform_on_worker(message)

      expect(message.reload.playback).to be_attached
    end

    it "never holds a team's video back for a chat video" do
      waiting_transcode(described_class::CHAT_PRIORITY)

      perform_on_worker(submission)

      expect(submission.reload.playback).to be_attached
    end
  end

  it "runs one conversion at a time on the worker" do
    expect(described_class.good_job_concurrency_rules).to contain_exactly(have_attributes(label: "transcode_video", apply_label: true, perform_limit: 1))
  end
end
