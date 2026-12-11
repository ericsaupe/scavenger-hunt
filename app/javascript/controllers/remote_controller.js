import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [ "button", "items", "reveal", "adjustmentForm", "points", "adjustmentError" ]
  static values = {
    url: String,
    playbackUrl: String,
    screenChatUrl: String,
    revealUrl: String,
    adjustmentsUrl: String,
    spotlightUrl: String,
    playing: Boolean,
    video: Boolean,
  }

  connect() {
    this.inFlight = false
    this.onKeydown = (event) => {
      if (event.target.closest("input, textarea, select") || document.querySelector(".modal-open, dialog[open]")) {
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
      const { attributeName, mutationType } = event.detail
      const openDialog = event.target instanceof HTMLDialogElement && attributeName === "open" && mutationType === "remove"
      const typed = (event.target.matches("input, textarea") && attributeName === "value") || (event.target.matches("option") && attributeName === "selected")
      const typedValue = typed && event.target.closest("[data-keep-typed-values]")
      if (openDialog || typedValue) {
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
    const response = await this.send(this.screenChatUrlValue, { screen_chat: toggle.checked ? toggle.dataset.on : toggle.dataset.off })
    if (!response?.ok) {
      toggle.checked = !toggle.checked
    }
  }

  clearSpotlight() {
    this.send(this.spotlightUrlValue, {}, "DELETE")
  }

  quickAmount(event) {
    this.pointsTarget.value = event.currentTarget.dataset.amount
  }

  async addAdjustment(event) {
    event.preventDefault()
    if (this.inFlight) {
      return
    }
    const form = this.adjustmentFormTarget
    const data = new FormData(form)
    const response = await this.send(this.adjustmentsUrlValue, {
      score_adjustment: { team_id: data.get("team_id"), points: data.get("points"), reason: data.get("reason") },
    }, "POST")
    if (!response) {
      this.adjustmentErrorTarget.textContent = "That didn't go through. Check the connection and try again."
    } else if (response.ok) {
      this.adjustmentErrorTarget.textContent = ""
      form.elements.points.value = ""
      form.elements.reason.value = ""
    } else if (response.status === 422) {
      const { errors } = await response.json()
      this.adjustmentErrorTarget.textContent = errors.join(" ")
    } else {
      this.adjustmentErrorTarget.textContent = "That didn't go through. Try again."
    }
  }

  removeAdjustment(event) {
    const { url, confirmText } = event.currentTarget.dataset
    if (confirm(confirmText)) {
      this.send(url, {}, "DELETE")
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
      return response
    } catch (error) {
      console.error(error)
      return false
    } finally {
      this.inFlight = false
      this.buttonTargets.forEach(button => button.disabled = false)
    }
  }
}
