import { Controller } from "@hotwired/stimulus"
import { uploadWithRetries } from "../uploads/direct_upload"
import { compressImage, mediaProblem, mediaType } from "../uploads/media"

const UPLOAD_FAILED = "Your photo couldn't be uploaded. Check your connection and try again."
const CAPTURE_GRACE_MS = 3000

export default class extends Controller {
  static targets = ["field", "signedId", "preview", "send", "caption", "thumbnail", "status", "progress", "remove"]
  static values = {
    maxVideoBytes: Number,
    maxVideoSeconds: Number,
    acceptedTypes: String,
    directUploadUrl: String,
    draft: Object,
    attempts: { type: Number, default: 3 },
    retryDelay: { type: Number, default: 1000 }
  }

  initialize() {
    this.generation = 0
    this.onReturn = () => {
      clearTimeout(this.returnTimer)
      this.returnTimer = setTimeout(() => {
        if (!this.fieldTarget.files.length) this.endCapture()
      }, CAPTURE_GRACE_MS)
    }
  }

  connect() {
    this.captureObserver = new MutationObserver(() => {
      if (!this.element.hasAttribute("data-capturing")) this.settle()
    })
    this.captureObserver.observe(this.element, { attributes: true, attributeFilter: ["data-capturing"] })
  }

  disconnect() {
    this.captureObserver.disconnect()
    window.removeEventListener("focus", this.onReturn)
    clearTimeout(this.returnTimer)
  }

  get uploading() {
    return this.element.hasAttribute("data-media-busy")
  }

  set uploading(on) {
    this.element.toggleAttribute("data-media-busy", on)
  }

  get busy() {
    return this.uploading || this.element.hasAttribute("data-capturing")
  }

  get draft() {
    if (!this.signedIdTarget.value) return null
    return { signedId: this.signedIdTarget.value, previewUrl: this.previewUrl, kind: this.kind }
  }

  draftValueChanged(draft) {
    if (!draft?.signedId) return
    this.element.removeAttribute("data-chat-media-draft-value")
    this.kind = draft.kind
    this.previewUrl = draft.previewUrl
    this.signedIdTarget.value = draft.signedId
    this.showPreview()
    this.ready()
  }

  get captureSheet() {
    return this.element.closest("[data-controller~=chat]")?.querySelector("[data-chat-target~=captureSheet]")
  }

  pick() {
    const sheet = this.captureSheet
    if (!sheet) {
      this.openPicker()
    } else if (!sheet.open) {
      sheet.showModal()
    }
  }

  capture(event) {
    const { accept, capture } = event.currentTarget.dataset
    const field = this.fieldTarget
    this.captureSheet?.close()
    field.accept = accept
    if (capture) {
      field.setAttribute("capture", capture)
    } else {
      field.removeAttribute("capture")
    }
    this.openPicker()
  }

  openPicker() {
    this.element.setAttribute("data-capturing", "")
    window.addEventListener("focus", this.onReturn, { once: true })
    this.fieldTarget.click()
  }

  cancelled() {
    this.endCapture()
  }

  endCapture() {
    this.element.removeAttribute("data-capturing")
    this.settle()
  }

  async changed() {
    const file = this.fieldTarget.files[0]
    if (!file) {
      this.endCapture()
      return
    }
    this.fieldTarget.value = ""
    const generation = ++this.generation
    const acceptHint = this.fieldTarget.getAttribute("accept")
    this.uploading = true
    this.element.removeAttribute("data-capturing")
    this.notice("")
    this.revoke()
    this.signedIdTarget.value = ""
    this.kind = mediaType(file, acceptHint).startsWith("video/") ? "video" : "photo"
    this.showPreview()
    this.progress(null)

    const problem = await mediaProblem(file, {
      maxVideoBytes: this.maxVideoBytesValue,
      maxVideoSeconds: this.maxVideoSecondsValue,
      acceptedTypes: this.acceptedTypesValue,
      acceptHint,
      unusableImageMessage: "That image type can't be used. Try a JPEG, PNG or HEIC photo."
    })
    if (generation !== this.generation) return
    if (problem) {
      this.fail(problem)
      return
    }

    const upload = await compressImage(file)
    if (generation !== this.generation) return
    this.previewUrl = URL.createObjectURL(upload)
    this.showThumbnail()

    try {
      const blob = await uploadWithRetries(upload, this.directUploadUrlValue, {
        attempts: this.attemptsValue,
        retryDelay: this.retryDelayValue,
        onProgress: (fraction) => {
          if (generation === this.generation) this.progress(fraction)
        }
      })
      if (generation !== this.generation) return
      this.signedIdTarget.value = blob.signed_id
      this.uploading = false
      this.ready()
      this.settle()
    } catch {
      if (generation !== this.generation) return
      this.fail(UPLOAD_FAILED)
    }
  }

  clear() {
    this.generation++
    this.uploading = false
    this.reset()
    this.settle()
    this.captionTarget.focus({ preventScroll: true })
  }

  sent(event) {
    if (!event.detail.success) return
    this.generation++
    this.reset()
  }

  fail(problem) {
    this.uploading = false
    this.reset()
    this.notice(problem)
    this.settle()
  }

  reset() {
    this.revoke()
    this.kind = null
    this.signedIdTarget.value = ""
    this.fieldTarget.value = ""
    this.previewTarget.hidden = true
    this.thumbnailTarget.replaceChildren()
    this.progressTarget.hidden = true
    this.captionTarget.required = true
    this.sendTarget.disabled = false
    this.element.removeAttribute("data-media-attached")
    this.dispatch("change")
  }

  revoke() {
    if (this.previewUrl) URL.revokeObjectURL(this.previewUrl)
    this.previewUrl = null
  }

  showPreview() {
    this.previewTarget.hidden = false
    this.removeTarget.setAttribute("aria-label", `Remove the ${this.kind}`)
    this.removeTarget.title = `Remove the ${this.kind}`
    this.captionTarget.required = false
    this.element.setAttribute("data-media-attached", "")
    this.showThumbnail()
    this.dispatch("change")
  }

  showThumbnail() {
    if (!this.previewUrl) {
      this.thumbnailTarget.replaceChildren()
      return
    }
    if (this.kind !== "video") {
      const image = document.createElement("img")
      image.src = this.previewUrl
      image.alt = ""
      image.className = "size-full object-cover"
      this.thumbnailTarget.replaceChildren(image)
      return
    }
    const video = document.createElement("video")
    video.src = `${this.previewUrl}#t=0.1`
    video.muted = true
    video.playsInline = true
    video.preload = "metadata"
    video.className = "size-full object-cover"
    const length = document.createElement("span")
    length.className = "absolute bottom-1 right-1 rounded bg-black/60 px-1 text-[10px] font-bold tabular-nums text-white empty:hidden"
    video.addEventListener("loadedmetadata", () => {
      if (!Number.isFinite(video.duration)) return
      const seconds = Math.round(video.duration)
      length.textContent = `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`
    }, { once: true })
    this.thumbnailTarget.replaceChildren(video, length)
  }

  progress(fraction) {
    this.sendTarget.disabled = true
    this.progressTarget.hidden = false
    if (fraction == null) {
      this.statusTarget.textContent = `Uploading ${this.kind}…`
      this.progressTarget.removeAttribute("value")
    } else {
      const percent = Math.round(fraction * 100)
      this.statusTarget.textContent = `Uploading ${this.kind}, ${percent}%`
      this.progressTarget.value = percent
    }
  }

  ready() {
    this.statusTarget.textContent = this.kind === "video" ? "Video ready" : "Photo ready"
    this.progressTarget.hidden = true
    this.sendTarget.disabled = false
  }

  settle() {
    if (!this.busy) this.dispatch("settle")
  }

  notice(text) {
    const notice = this.element.parentElement.querySelector("[id^='chat_notice_']")
    if (notice) notice.textContent = text
  }
}
