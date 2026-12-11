import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["dialog", "stage", "avatar", "sender", "meta", "caption"]

  open(event) {
    const button = event.currentTarget
    const data = button.dataset
    this.opener = button
    this.stageTarget.replaceChildren(this.build(data))
    this.avatarTarget.src = data.mediaViewerAvatar || ""
    this.senderTarget.textContent = data.mediaViewerSender || ""
    this.metaTarget.textContent = this.meta(data)
    this.captionTarget.textContent = data.mediaViewerCaption || ""
    this.captionTarget.hidden = !data.mediaViewerCaption
    this.dialogTarget.dataset.messageId = data.mediaViewerMessageId
    this.dialogTarget.showModal()
  }

  build(data) {
    const className = "max-h-full max-w-full object-contain"
    if (data.mediaViewerKind === "video") {
      const video = document.createElement("video")
      video.className = className
      video.controls = true
      video.autoplay = true
      video.playsInline = true
      if (data.mediaViewerPoster) video.poster = data.mediaViewerPoster
      video.src = data.mediaViewerSrc
      return video
    }
    const image = document.createElement("img")
    image.className = className
    image.alt = data.mediaViewerCaption || ""
    image.src = data.mediaViewerSrc
    return image
  }

  meta(data) {
    const at = new Date(data.mediaViewerSentAt)
    const hours = at.getHours() % 12 || 12
    const time = `${hours}:${String(at.getMinutes()).padStart(2, "0")}`
    return [data.mediaViewerTeam, time].filter(Boolean).join(", ")
  }

  close() {
    if (this.dialogTarget.open) this.dialogTarget.close()
  }

  backdrop(event) {
    if (event.target === this.dialogTarget || event.target === this.stageTarget) this.close()
  }

  cancelled() {
    this.clear()
  }

  closed() {
    this.clear()
    const opener = this.opener
    this.opener = null
    if (opener?.isConnected) opener.focus({ preventScroll: true })
  }

  clear() {
    for (const video of this.stageTarget.querySelectorAll("video")) {
      video.pause()
      video.removeAttribute("src")
      video.load()
    }
    this.stageTarget.replaceChildren()
  }

  disconnect() {
    this.clear()
  }
}
