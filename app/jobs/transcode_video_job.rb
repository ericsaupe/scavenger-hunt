# frozen_string_literal: true

class TranscodeVideoJob < ApplicationJob
  include GoodJob::ActiveJobExtensions::Concurrency

  TOO_LONG = "Videos must be #{PlayableMedia::MAX_VIDEO_SECONDS} seconds or shorter. Try a shorter clip."
  INCOMPLETE = "The video didn't upload completely. Please try again."
  CHAT_PRIORITY = 10

  queue_as :default
  queue_with_priority { CHAT_PRIORITY if arguments.first.is_a?(Message) }
  discard_on ActiveJob::DeserializationError
  good_job_concurrency_rule(label: "transcode_video", apply_label: true, perform_limit: 1)
  retry_on GoodJob::ActiveJobExtensions::Concurrency::ConcurrencyExceededError, attempts: Float::INFINITY, wait: 5.seconds
  before_perform :yield_to_higher_priority_transcodes, prepend: true

  def perform(record)
    return unless record.class.video_transcoding? && record.video? && !record.playback.attached?

    source = record.playable_attachment.blob
    source.analyze
    probed_duration = source.metadata[:duration]
    return refuse(record, source, TOO_LONG) if probed_duration.to_f > PlayableMedia::MAX_VIDEO_SECONDS

    PlayableMedia::POSTER_SIZES.each_key { |size| record.poster(size).processed }
    source.open do |original|
      Dir.mktmpdir("transcode") do |dir|
        playback = VideoTranscoder.transcode(original.path, File.join(dir, "playback.mp4"))
        return refuse(record, source, TOO_LONG) if probed_duration.nil? && too_long?(playback)

        File.open(playback, "rb") do |io|
          record.with_lock do
            record.playback.attach(io:, filename: "playback.mp4", content_type: "video/mp4", identify: false) if record.playable_attachment.blob == source
          end
        end
      end
    end
  rescue ActiveStorage::IntegrityError
    refuse(record, source, INCOMPLETE)
  rescue => error
    current = record.class.find_by(id: record.id)
    return unless current&.playable_attachment&.blob == source

    Rails.error.report(error, handled: true, context: {record: record.to_global_id.to_s})
    give_up(current, source)
  end

  private

  # GoodJob hands a freed slot to the longest-waiting job, not the highest priority one,
  # so a chat video steps aside while any team video is still waiting.
  def yield_to_higher_priority_transcodes
    return unless GoodJob::CurrentThread.active_job_id == job_id

    waiting = GoodJob::Job.labeled("transcode_video").where(finished_at: nil, priority: ...priority.to_i)
    raise GoodJob::ActiveJobExtensions::Concurrency::ConcurrencyExceededError if waiting.exists?
  end

  def too_long?(playback)
    VideoTranscoder.duration(playback).to_f > PlayableMedia::MAX_VIDEO_SECONDS + 0.1
  end

  def refuse(record, source, message)
    refused = record.with_lock do
      next false unless record.playable_attachment.blob == source

      record.playable_attachment.purge
      true
    end
    return unless refused

    record.media_refused(message)
  end

  def give_up(record, source)
    source.update!(metadata: source.metadata.merge(playback_failed: true))
    record.touch
  end
end
