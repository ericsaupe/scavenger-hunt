import { Controller } from "@hotwired/stimulus"
import { addBanner } from "../banners"
import { uploadWithRetries } from "../uploads/direct_upload"
import { compressImage, mediaProblem } from "../uploads/media"
import { enqueue } from "../uploads/queue"
import { registerSync } from "../uploads/drain"
import { showIdle, showPending, showQueued } from "../uploads/pending"

const UPLOAD_FAILED = "Your photo couldn't be uploaded. Check your connection and try again."

export default class extends Controller {
  static targets = [ "field", "form", "slot", "hint", "capturedAt" ]
  static values = {
    submitting: { type: Boolean, default: false },
    maxVideoBytes: Number,
    maxVideoSeconds: Number,
    acceptedTypes: String,
    attempts: { type: Number, default: 3 },
    retryDelay: { type: Number, default: 1000 }
  }

  async submitForm() {
    if (this.submittingValue) {
      return
    }

    const file = this.fieldTarget.files[0]
    if (!file) {
      return
    }

    this.submittingValue = true
    this.capturedAtTarget.value = new Date().toISOString()

    const problem = await mediaProblem(file, {
      maxVideoBytes: this.maxVideoBytesValue,
      maxVideoSeconds: this.maxVideoSecondsValue,
      acceptedTypes: this.acceptedTypesValue,
      acceptHint: this.fieldTarget.getAttribute("accept")
    })
    if (problem) {
      this.submittingValue = false
      this.fieldTarget.value = ""
      delete this.element.dataset.capturing
      addBanner(problem)
      return
    }

    delete this.element.dataset.capturing
    const uploading = !!this.element.dataset.uploading
    this.retake = !!this.element.dataset.found || uploading
    showPending(this.element, file)
    this.pendingFile = await compressImage(file)

    if (navigator.onLine && !uploading) {
      this.retryUpload()
    } else {
      this.queue()
    }
  }

  async upload() {
    const blob = await uploadWithRetries(this.pendingFile, this.fieldTarget.dataset.directUploadUrl, {
      attempts: this.attemptsValue,
      retryDelay: this.retryDelayValue
    })
    this.setSignedId(blob.signed_id)
    this.fieldTarget.disabled = true
    this.formTarget.requestSubmit()
  }

  retryUpload() {
    this.submittingValue = true
    this.element.dataset.uploading = "true"
    this.upload().catch(() => this.queue())
  }

  submitEnd(event) {
    if (event.detail.success || event.detail.fetchResponse?.statusCode === 422 || !this.element.isConnected) {
      return
    }

    if (!event.detail.fetchResponse) {
      this.queue()
      return
    }

    this.submittingValue = false
    showIdle(this.element)
    addBanner(UPLOAD_FAILED, {
      actionLabel: "Try again",
      onAction: () => {
        this.submittingValue = true
        this.element.dataset.uploading = "true"
        this.formTarget.requestSubmit()
      }
    })
  }

  async queue() {
    const file = this.pendingFile
    await enqueue({
      submissionId: Number(this.element.dataset.submissionId),
      itemId: Number(this.element.dataset.item),
      teamId: Number(this.element.dataset.team),
      capturedAt: this.capturedAtTarget.value,
      file,
      retake: this.retake,
      directUploadUrl: this.fieldTarget.dataset.directUploadUrl,
      updateUrl: this.formTarget.action
    })
    this.submittingValue = false
    this.fieldTarget.disabled = false
    this.fieldTarget.value = ""
    showQueued(this.element, file)
    registerSync()
  }

  setSignedId(signedId) {
    let input = this.formTarget.querySelector("input[type=hidden][name='submission[photo]']")
    if (!input) {
      input = document.createElement("input")
      input.type = "hidden"
      input.name = "submission[photo]"
      this.formTarget.appendChild(input)
    }
    input.value = signedId
  }

  openFileField() {
    this.fieldTarget.click()
  }
}
