import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [ "button", "items", "reveal" ]
  static values = {
    url: String,
    playbackUrl: String,
    screenChatUrl: String,
    revealUrl: String,
    playing: Boolean,
    video: Boolean,
  }

  connect() {
    this.inFlight = false
    this.onKeydown = (event) => {
      if (event.target.closest("input, textarea") || document.querySelector(".modal-open, dialog[open]")) {
        return
      }
      if (event.key === "ArrowRight") {
        event.preventDefault()
        this.next()
      } else if (event.key === "ArrowLeft") {
        event.preventDefault()
        this.previous()
      } else if (event.key === " " && this.videoValue && !event.target.closest("button")) {
        event.preventDefault()
        this.toggle()
      }
    }
    document.addEventListener("keydown", this.onKeydown)
    this.onBeforeMorphAttribute = (event) => {
      if (event.target instanceof HTMLDialogElement && event.detail.attributeName === "open" && event.detail.mutationType === "remove") {
        event.preventDefault()
      }
    }
    document.addEventListener("turbo:before-morph-attribute", this.onBeforeMorphAttribute)
  }

  disconnect() {
    document.removeEventListener("keydown", this.onKeydown)
    document.removeEventListener("turbo:before-morph-attribute", this.onBeforeMorphAttribute)
  }

  next() {
    this.send(this.urlValue, { direction: "next" })
  }

  previous() {
    this.send(this.urlValue, { direction: "previous" })
  }

  jump(event) {
    this.closeItems()
    this.send(this.urlValue, { slide: event.currentTarget.dataset.slide })
  }

  openItems() {
    if (this.hasItemsTarget && !this.itemsTarget.open) {
      this.itemsTarget.showModal()
    }
  }

  closeItems() {
    if (this.hasItemsTarget && this.itemsTarget.open) {
      this.itemsTarget.close()
    }
  }

  openReveal() {
    if (this.hasRevealTarget && !this.revealTarget.open) {
      this.revealTarget.showModal()
    }
  }

  closeReveal() {
    if (this.hasRevealTarget && this.revealTarget.open) {
      this.revealTarget.close()
    }
  }

  reveal() {
    this.closeReveal()
    this.send(this.revealUrlValue, {}, "POST")
  }

  play() {
    this.playback("play")
  }

  pause() {
    this.playback("pause")
  }

  toggle() {
    this.playingValue ? this.pause() : this.play()
  }

  replay() {
    this.playback("replay")
  }

  mute() {
    this.playback("mute")
  }

  unmute() {
    this.playback("unmute")
  }

  playback(action) {
    this.send(this.playbackUrlValue, { playback: { action } })
  }

  async screenChat(event) {
    const toggle = event.target
    const sent = await this.send(this.screenChatUrlValue, { screen_chat: toggle.checked ? toggle.dataset.on : toggle.dataset.off })
    if (!sent) {
      toggle.checked = !toggle.checked
    }
  }

  async send(url, body, method = "PATCH") {
    if (this.inFlight) {
      return false
    }

    this.inFlight = true
    this.buttonTargets.forEach(button => button.disabled = true)
    try {
      const response = await fetch(url, {
        method,
        headers: {
          "Accept": "application/json",
          "Content-Type": "application/json",
          "X-CSRF-Token": document.head.querySelector(`meta[name="csrf-token"]`)?.getAttribute("content"),
        },
        body: JSON.stringify(body),
      })
      if (!response.ok) {
        console.error(`Remote command failed with status ${response.status}`)
      }
      return response.ok
    } catch (error) {
      console.error(error)
      return false
    } finally {
      this.inFlight = false
      this.buttonTargets.forEach(button => button.disabled = false)
    }
  }
}
