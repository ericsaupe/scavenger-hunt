import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["dialog", "stage", "avatar", "sender", "meta", "caption", "spotlight", "show", "clear", "error"]

  connect() {
    this.onLoad = () => this.syncSpotlight()
    document.addEventListener("turbo:load", this.onLoad)
  }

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
    this.syncSpotlight()
    this.dialogTarget.showModal()
  }

  get spotlightState() {
    return document.getElementById("media_spotlight_state")
  }

  syncSpotlight() {
    if (!this.hasSpotlightTarget) return
    const state = this.spotlightState
    const holder = state?.dataset.remote === "true"
    const current = holder && state.dataset.messageId === this.dialogTarget.dataset.messageId
    this.spotlightTarget.hidden = !holder
    this.showTarget.hidden = current
    this.clearTarget.hidden = !current
    this.errorTarget.hidden = true
  }

  spotlight(event) {
    const messageId = this.dialogTarget.dataset.messageId
    this.command(event, "PATCH", { message_id: messageId }, messageId)
  }

  clearSpotlight(event) {
    this.command(event, "DELETE", {}, "")
  }

  async command(event, method, body, spotlighted) {
    const buttons = [this.showTarget, this.clearTarget]
    buttons.forEach(button => button.disabled = true)
    this.errorTarget.hidden = true
    let response = null
    try {
      response = await fetch(event.params.url, {
        method,
        headers: {
          "Accept": "application/json",
          "Content-Type": "application/json",
          "X-CSRF-Token": document.head.querySelector(`meta[name="csrf-token"]`)?.getAttribute("content"),
        },
        body: JSON.stringify(body),
      })
    } catch (error) {
      console.error(error)
    } finally {
      buttons.forEach(button => button.disabled = false)
    }
    if (response?.ok) {
      if (this.spotlightState) this.spotlightState.dataset.messageId = spotlighted
      this.close()
      this.dispatch("spotlighted")
    } else {
      this.errorTarget.hidden = false
    }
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
    document.removeEventListener("turbo:load", this.onLoad)
    this.clear()
  }
}
