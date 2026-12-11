import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["list"]
  static values = { mode: String, limit: Number }

  connect() {
    this.observer = new MutationObserver((mutations) => this.changed(mutations))
    this.observer.observe(this.listTarget, { childList: true })
    this.onBeforeRender = (event) => this.reconcile(event.detail.newBody)
    document.addEventListener("turbo:before-render", this.onBeforeRender)
    for (const message of this.messages) {
      this.admit(message)
    }
  }

  disconnect() {
    this.observer.disconnect()
    document.removeEventListener("turbo:before-render", this.onBeforeRender)
  }

  modeValueChanged() {
    if (this.hasListTarget) {
      this.prune()
    }
  }

  get messages() {
    return Array.from(this.listTarget.querySelectorAll(":scope > [data-message-id]"))
  }

  changed(mutations) {
    for (const mutation of mutations) {
      for (const node of mutation.addedNodes) {
        if (node.nodeType === Node.ELEMENT_NODE && node.hasAttribute("data-message-id")) {
          this.admit(node)
        }
      }
    }
  }

  reconcile(newBody) {
    const fresh = newBody?.querySelector(`#${this.element.id}`)
    if (!fresh || fresh.dataset.screenChatModeValue === this.modeValue) {
      return
    }
    this.modeValue = fresh.dataset.screenChatModeValue
    for (const row of fresh.querySelectorAll(`#${this.listTarget.id} > [data-message-id]`)) {
      if (document.getElementById(row.id)) {
        continue
      }
      const id = Number(row.dataset.messageId)
      const next = this.messages.find((message) => Number(message.dataset.messageId) > id)
      this.listTarget.insertBefore(row.cloneNode(true), next ?? null)
    }
  }

  admit(message) {
    if (!this.welcome(message)) {
      message.remove()
      return
    }
    this.trim()
  }

  welcome(message) {
    if (message.hasAttribute("data-removed")) {
      return false
    }
    return this.modeValue !== "announcements" || message.hasAttribute("data-announcement")
  }

  prune() {
    for (const message of this.messages) {
      if (!this.welcome(message)) {
        message.remove()
      }
    }
  }

  trim() {
    const messages = this.messages
    for (const message of messages.slice(0, Math.max(0, messages.length - this.limitValue))) {
      message.remove()
    }
  }
}
