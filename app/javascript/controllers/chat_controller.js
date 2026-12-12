import { Controller } from "@hotwired/stimulus"

const VISIT_GRACE_MS = 10000
const SEND_FAILED = "Couldn't send. Tap send to try again."
const FOCUSABLE = "a[href], button:not([disabled]), input:not([disabled]):not([type=hidden]), textarea:not([disabled]), [tabindex]:not([tabindex='-1'])"

export default class extends Controller {
  static targets = ["pill", "sheet", "box", "badge", "scroller", "frame", "form", "input", "counter", "nameForm", "nameInput", "announcement", "announcementToggle", "captureSheet"]
  static values = { huntId: Number, viewer: String, url: String, max: Number }

  connect() {
    this.storageKey = `party_chat_seen_${this.huntIdValue}`
    this.lostConnection = false
    this.atBottom = true
    this.source = this.element.querySelector("turbo-cable-stream-source")
    this.sourceObserver = new MutationObserver(() => this.connectionChanged())
    if (this.source) {
      this.sourceObserver.observe(this.source, { attributes: true, attributeFilter: ["connected"] })
    }
    this.listObserver = new MutationObserver((mutations) => this.listChanged(mutations))
    this.listObserver.observe(this.frameTarget, { childList: true, subtree: true })
    this.onVisibilityChange = () => {
      if (document.visibilityState === "visible") {
        this.refresh()
      }
    }
    document.addEventListener("visibilitychange", this.onVisibilityChange)
    this.onKeydown = (event) => this.keydown(event)
    document.addEventListener("keydown", this.onKeydown)
    this.onBeforeRender = (event) => this.syncWithRender(event)
    document.addEventListener("turbo:before-render", this.onBeforeRender)
    this.onBeforeFrameRender = (event) => this.beforeFrameRender(event)
    this.frameTarget.addEventListener("turbo:before-frame-render", this.onBeforeFrameRender)
    this.onMediaChange = () => this.updatePlaceholder()
    this.element.addEventListener("chat-media:change", this.onMediaChange)
    this.onMediaSettle = () => this.reloadHeld()
    this.element.addEventListener("chat-media:settle", this.onMediaSettle)
    this.onSpotlighted = () => this.close()
    this.element.addEventListener("media-viewer:spotlighted", this.onSpotlighted)
    this.onVisit = () => {
      this.visitStartedAt = Date.now()
    }
    document.addEventListener("turbo:visit", this.onVisit)
    this.onLoad = () => {
      this.visitStartedAt = null
      if (this.reloadAfterVisit) {
        this.reloadAfterVisit = false
        this.reload()
      }
    }
    document.addEventListener("turbo:load", this.onLoad)

    this.decorate(this.element)
    this.updateBadge()
    this.count()
    if (this.open) {
      this.followViewport()
      this.scrollToBottom()
    }
  }

  disconnect() {
    this.sourceObserver.disconnect()
    this.listObserver.disconnect()
    document.removeEventListener("visibilitychange", this.onVisibilityChange)
    document.removeEventListener("keydown", this.onKeydown)
    document.removeEventListener("turbo:before-render", this.onBeforeRender)
    this.frameTarget.removeEventListener("turbo:before-frame-render", this.onBeforeFrameRender)
    this.element.removeEventListener("chat-media:change", this.onMediaChange)
    this.element.removeEventListener("chat-media:settle", this.onMediaSettle)
    this.element.removeEventListener("media-viewer:spotlighted", this.onSpotlighted)
    document.removeEventListener("turbo:visit", this.onVisit)
    document.removeEventListener("turbo:load", this.onLoad)
    this.unfollowViewport()
  }

  get open() {
    return this.sheetTarget.classList.contains("modal-open")
  }

  show() {
    this.opener = document.activeElement
    this.sheetTarget.classList.add("modal-open")
    this.followViewport()
    this.markSeen()
    this.scrollToBottom()
    this.pendingFocus = true
    if (this.hasInputTarget && !this.inputTarget.closest("form").classList.contains("hidden")) {
      this.focus(this.inputTarget)
    } else if (this.hasNameInputTarget) {
      this.focus(this.nameInputTarget)
    }
  }

  close() {
    if (!this.open) return
    this.sheetTarget.classList.remove("modal-open")
    this.unfollowViewport()
    this.boxTarget.style.transform = ""
    const opener = this.opener?.isConnected ? this.opener : this.pillTarget
    this.opener = null
    opener.focus({ preventScroll: true })
  }

  // A phone's keyboard shrinks only the visual viewport, so a fixed sheet laid
  // out against the layout viewport ends up underneath it. While open, the
  // sheet covers just the part of the page that is still visible.
  followViewport() {
    if (!window.visualViewport || this.viewport) return
    this.viewport = window.visualViewport
    this.onViewportChange ||= () => this.fitToViewport()
    this.viewport.addEventListener("resize", this.onViewportChange)
    this.viewport.addEventListener("scroll", this.onViewportChange)
    this.fitToViewport()
  }

  unfollowViewport() {
    if (!this.viewport) return
    this.viewport.removeEventListener("resize", this.onViewportChange)
    this.viewport.removeEventListener("scroll", this.onViewportChange)
    this.viewport = null
    this.sheetTarget.style.top = ""
    this.sheetTarget.style.height = ""
    this.boxTarget.style.maxHeight = ""
  }

  fitToViewport() {
    const { offsetTop, height } = this.viewport
    this.sheetTarget.style.top = `${offsetTop}px`
    this.sheetTarget.style.height = `${height}px`
    this.boxTarget.style.maxHeight = `${height * 0.85}px`
    if (this.atBottom) {
      this.scrollToBottom()
    }
  }

  keydown(event) {
    if (!this.open) return
    if (document.querySelector("[data-testid='media-viewer'][open]")) return
    if (this.hasCaptureSheetTarget && this.captureSheetTarget.open) return
    if (event.key === "Escape") {
      event.preventDefault()
      this.close()
    } else if (event.key === "Tab") {
      this.trapFocus(event)
    }
  }

  trapFocus(event) {
    const focusable = Array.from(this.boxTarget.querySelectorAll(FOCUSABLE)).filter((element) => element.offsetParent !== null)
    if (focusable.length === 0) return
    const first = focusable[0]
    const last = focusable[focusable.length - 1]
    const inside = this.boxTarget.contains(document.activeElement)
    if (event.shiftKey && (document.activeElement === first || !inside)) {
      event.preventDefault()
      last.focus()
    } else if (!event.shiftKey && (document.activeElement === last || !inside)) {
      event.preventDefault()
      first.focus()
    }
  }

  // A page visit moves this permanent element into the new body, and Turbo
  // restarts a frame load that was still in flight when it moved, so the
  // sheet would render twice. Reload once after the visit lands instead.
  refresh() {
    setTimeout(() => {
      if (this.visitStartedAt > Date.now() - VISIT_GRACE_MS) {
        this.reloadAfterVisit = true
      } else {
        this.reload()
      }
    })
  }

  reload() {
    if (this.heldRender) {
      if (this.mediaBusy) return
      this.resumeRender()
    }
    const frame = this.frameTarget
    if (frame.src) {
      frame.reload()
    } else {
      frame.src = this.urlValue
    }
  }

  syncWithRender(event) {
    const root = event.detail.newBody?.querySelector(`#${this.element.id}`)
    if (!root) return
    const pill = root.querySelector("[data-chat-target~='pill']")
    if (pill) {
      this.pillTarget.className = pill.className
    }
    const fresh = root.querySelector(`#${this.frameTarget.id}`)
    if (!fresh || fresh.dataset.chatRole === this.shownRole) return
    this.frameTarget.dataset.chatRole = fresh.dataset.chatRole
    this.refresh()
  }

  get shownRole() {
    const box = this.frameTarget.querySelector("[data-chat-box]")
    if (!box) return this.frameTarget.dataset.chatRole
    return box.hasAttribute("data-chat-organizer") ? "organizer" : "guest"
  }

  // Replacing the composer while the photo picker is open or an upload is
  // running would lose the pick or the upload, so the frame waits for it.
  // The held page is stale by the time it lands (streamed messages, a new
  // name), so letting it through is always followed by a fresh reload.
  beforeFrameRender(event) {
    if (event.target !== this.frameTarget) return
    if (this.mediaBusy) {
      event.preventDefault()
      this.heldRender = event.detail.resume
    } else {
      this.snapshotComposer()
    }
  }

  reloadHeld() {
    if (this.heldRender) this.reload()
  }

  resumeRender() {
    const resume = this.heldRender
    this.heldRender = null
    this.snapshotComposer()
    resume()
  }

  get mediaBusy() {
    return this.hasFormTarget && this.formTarget.matches("[data-capturing], [data-media-busy]")
  }

  get media() {
    if (!this.hasFormTarget) return null
    return this.application.getControllerForElementAndIdentifier(this.formTarget, "chat-media")
  }

  capture(event) {
    const media = this.media
    if (media) {
      media.capture(event)
    } else {
      this.captureSheetTarget.close()
    }
  }

  snapshotComposer() {
    this.draftInput = this.hasInputTarget ? this.inputTarget : null
    this.draft = this.draftInput?.value ?? null
    this.draftAnnouncement = this.hasAnnouncementToggleTarget && this.announcementToggleTarget.getAttribute("aria-pressed") === "true"
    this.draftMedia = this.media?.draft ?? null
  }

  connectionChanged() {
    if (!this.source.hasAttribute("connected")) {
      this.lostConnection = true
    } else if (this.lostConnection) {
      this.lostConnection = false
      this.refresh()
    }
  }

  listChanged(mutations) {
    let messagesAdded = false
    for (const mutation of mutations) {
      for (const node of mutation.addedNodes) {
        if (node.nodeType !== Node.ELEMENT_NODE) continue
        this.decorate(node)
        if (node.matches("[data-message-id]") || node.querySelector("[data-message-id]")) {
          messagesAdded = true
        }
      }
    }
    if (!messagesAdded) return
    if (this.open) {
      this.markSeen()
      if (this.atBottom) {
        this.scrollToBottom()
      }
    } else {
      this.updateBadge()
    }
  }

  decorate(root) {
    const messages = root.matches?.("[data-message-id]") ? [root] : root.querySelectorAll("[data-message-id]")
    for (const message of messages) {
      if (message.dataset.sender === this.viewerValue) {
        message.setAttribute("data-own", "")
      }
    }
    for (const time of root.querySelectorAll("time[data-chat-time]")) {
      const at = new Date(time.dateTime)
      const hours = at.getHours() % 12 || 12
      time.textContent = `${hours}:${String(at.getMinutes()).padStart(2, "0")}`
    }
  }

  get messageElements() {
    return Array.from(this.frameTarget.querySelectorAll("[data-message-id]"))
  }

  get seenId() {
    try {
      return Number(localStorage.getItem(this.storageKey)) || 0
    } catch {
      return 0
    }
  }

  markSeen() {
    const latest = Math.max(0, ...this.messageElements.map((element) => Number(element.dataset.messageId)))
    if (latest > this.seenId) {
      try {
        localStorage.setItem(this.storageKey, latest)
      } catch {}
    }
    this.updateBadge()
  }

  updateBadge() {
    const seen = this.seenId
    const unread = this.open ? 0 : this.messageElements.filter((element) =>
      Number(element.dataset.messageId) > seen && element.dataset.sender !== this.viewerValue
    ).length
    this.badgeTarget.hidden = unread === 0
    this.badgeTarget.textContent = unread > 99 ? "99+" : unread
  }

  scrolled() {
    const scroller = this.scrollerTarget
    this.atBottom = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 120
  }

  scrollToBottom() {
    this.atBottom = true
    requestAnimationFrame(() => {
      if (!this.hasScrollerTarget) return
      this.scrollerTarget.scrollTop = this.scrollerTarget.scrollHeight
    })
  }

  focus(field) {
    requestAnimationFrame(() => field.focus({ preventScroll: true }))
  }

  count() {
    if (!this.hasCounterTarget || !this.hasInputTarget) return
    const length = this.inputTarget.value.length
    this.counterTarget.textContent = `${length}/${this.maxValue}`
    this.counterTarget.classList.toggle("text-error", length > this.maxValue - 20)
  }

  formTargetConnected(form) {
    this.onFetchResponse ||= (event) => this.keepFailedResponse(event)
    form.addEventListener("turbo:before-fetch-response", this.onFetchResponse)
    setTimeout(() => this.reloadHeld())
  }

  formTargetDisconnected(form) {
    form.removeEventListener("turbo:before-fetch-response", this.onFetchResponse)
  }

  keepFailedResponse(event) {
    const response = event.detail.fetchResponse
    if (response.succeeded || this.rendersNotice(response)) return
    event.preventDefault()
  }

  rendersNotice(response) {
    return response?.contentType?.includes("turbo-stream") ?? false
  }

  sent(event) {
    if (!event.detail.success) {
      if (!this.rendersNotice(event.detail.fetchResponse)) {
        this.notice(SEND_FAILED)
      }
      return
    }
    this.formTarget.reset()
    this.setAnnouncement(false)
    this.count()
    this.scrollToBottom()
    this.focus(this.inputTarget)
  }

  notice(text) {
    const notice = document.getElementById(`chat_notice_${this.huntIdValue}`)
    if (notice) notice.textContent = text
  }

  toggleAnnouncement() {
    this.setAnnouncement(this.announcementToggleTarget.getAttribute("aria-pressed") !== "true")
    this.focus(this.inputTarget)
  }

  setAnnouncement(on) {
    if (!this.hasAnnouncementToggleTarget) return
    this.announcementToggleTarget.setAttribute("aria-pressed", String(on))
    this.announcementTarget.value = on ? "1" : "0"
    this.updatePlaceholder()
  }

  updatePlaceholder() {
    if (!this.hasInputTarget) return
    if (this.inputTarget.form?.hasAttribute("data-media-attached")) {
      this.inputTarget.placeholder = "Add a caption"
    } else if (this.hasAnnouncementToggleTarget && this.announcementToggleTarget.getAttribute("aria-pressed") === "true") {
      this.inputTarget.placeholder = "Announce to all"
    } else {
      this.inputTarget.placeholder = "Message everyone"
    }
  }

  editName() {
    this.nameFormTarget.classList.remove("hidden")
    this.formTarget.classList.add("hidden")
    this.nameInputTarget.select()
    this.focus(this.nameInputTarget)
  }

  nameSubmitted() {
    this.pendingFocus = true
  }

  inputTargetConnected(input) {
    if (input !== this.draftInput) {
      if (this.draft != null) {
        input.value = this.draft
        this.count()
      }
      if (this.draftAnnouncement) {
        this.setAnnouncement(true)
      }
      if (this.draftMedia) {
        input.form?.setAttribute("data-chat-media-draft-value", JSON.stringify(this.draftMedia))
      }
      this.draft = null
      this.draftAnnouncement = false
      this.draftMedia = null
      this.draftInput = null
    }
    if (this.pendingFocus && this.open) {
      this.pendingFocus = false
      this.focus(input)
    }
  }

  scrollerTargetConnected() {
    if (this.open) {
      this.scrollToBottom()
    }
  }

  dragStart(event) {
    this.dragFrom = event.clientY
    event.currentTarget.setPointerCapture(event.pointerId)
  }

  dragMove(event) {
    if (this.dragFrom === undefined) return
    const distance = Math.max(0, event.clientY - this.dragFrom)
    this.boxTarget.style.transform = `translateY(${distance}px)`
  }

  dragEnd(event) {
    if (this.dragFrom === undefined) return
    const distance = event.clientY - this.dragFrom
    this.dragFrom = undefined
    if (distance > 80) {
      this.close()
    } else {
      this.boxTarget.style.transform = ""
    }
  }
}
