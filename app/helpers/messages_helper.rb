# frozen_string_literal: true

module MessagesHelper
  def media_viewer_data(message)
    {
      media_viewer_src: message.video? ? message.media_url : message.large_variant_url,
      media_viewer_kind: message.video? ? "video" : "image",
      media_viewer_poster: message.poster_url,
      media_viewer_caption: message.content,
      media_viewer_message_id: message.id,
      media_viewer_sender: message.sender_name,
      media_viewer_team: message.team&.name,
      media_viewer_avatar: message.avatar_url,
      media_viewer_sent_at: message.created_at.iso8601
    }
  end

  def composer_form_data(media:)
    data = {chat_target: "form", action: "turbo:submit-end->chat#sent"}
    return data unless media

    data.merge(
      controller: "chat-media",
      action: "turbo:submit-end->chat#sent turbo:submit-end->chat-media#sent",
      chat_media_max_video_bytes_value: PlayableMedia::MAX_VIDEO_BYTES,
      chat_media_max_video_seconds_value: PlayableMedia::MAX_VIDEO_SECONDS,
      chat_media_accepted_types_value: PlayableMedia::LIBRARY_TYPES.join(","),
      chat_media_direct_upload_url_value: rails_direct_uploads_path
    )
  end

  def media_button_data(message)
    media_viewer_data(message).merge(action: "media-viewer#open", testid: "chat-media")
  end
end
