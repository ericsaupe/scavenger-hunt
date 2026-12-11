# frozen_string_literal: true

module PresentationHelper
  CONFETTI_COLORS = %w[#ffb703 #d7263d #2452e0 #ffffff #1f9d55].freeze

  def spotlight_caption_classes(caption)
    size = if caption.length <= 40
      "text-[56px]"
    elsif caption.length <= 100
      "text-[40px]"
    else
      "text-[30px]"
    end
    "display mt-3 line-clamp-4 #{size} font-extrabold leading-[1.2] wrap-anywhere"
  end

  def print_tilt(submission)
    (((submission.id * 7919) % 31) / 10.0 - 1.5).round(1)
  end

  def remote_data(hunt, slide)
    code = hunt.code.upcase
    {
      controller: "remote live",
      remote_url_value: hunt_presentation_path(code),
      remote_playback_url_value: playback_hunt_presentation_path(code),
      remote_screen_chat_url_value: screen_chat_hunt_presentation_path(code),
      remote_reveal_url_value: reveal_hunt_presentation_path(code),
      remote_adjustments_url_value: hunt_score_adjustments_path(code),
      remote_spotlight_url_value: spotlight_hunt_presentation_path(code),
      remote_playing_value: hunt.playing?,
      remote_video_value: slide.video?,
      live_refresh_in_value: refresh_in(hunt)
    }
  end

  def spotlight_on_screen(hunt)
    return unless Flipper.enabled?(:chat_media)

    message = hunt.spotlight_message
    message if message&.media?
  end

  def spotlight_noun(message)
    message.video? ? "video" : "photo"
  end

  def spotlight_team(message)
    message.team&.name || ("Organizer" if message.organizer?)
  end

  def spotlight_line(message)
    ["#{message.sender_name}'s #{spotlight_noun(message)}", spotlight_team(message)].compact.join(", ")
  end

  def spotlight_thumbnail_url(message)
    message.video? ? message.poster_url(:small) : message.small_variant_url
  end

  def spotlight_playback_data(hunt)
    {controller: "playback", playback_follow_value: true, playback_state_value: "playing", playback_muted_value: hunt.presentation_muted}
  end

  def spotlight_state_data(hunt)
    {remote: hunt.remote_holder?(cookies[:user_id]), message_id: hunt.spotlight_message_id, testid: "spotlight-state"}
  end

  def refresh_in(hunt)
    ((hunt.ends_at - Time.current) * 1000).ceil if hunt.time_locked?
  end

  def static_confetti(count: 60)
    random = Random.new(count)
    safe_join(Array.new(count) do |i|
      tag.span(class: "confetti",
        style: "left:#{random.rand(100)}%;top:#{random.rand(100)}%;--rotate:#{random.rand(360)}deg;--scale:#{random.rand(0.6..1.4).round(2)};background:#{CONFETTI_COLORS[i % CONFETTI_COLORS.size]}")
    end)
  end
end
