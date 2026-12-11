import Compress from "compress.js"

export const TYPES_BY_EXTENSION = {
  jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", gif: "image/gif", webp: "image/webp", heic: "image/heic", heif: "image/heif", avif: "image/avif",
  mp4: "video/mp4", mov: "video/quicktime", webm: "video/webm", "3gp": "video/3gpp"
}

// Android's camera sometimes hands back a file with no type at all, so fall back
// to the extension and otherwise let the server identify the bytes.
export function mediaType(file, acceptHint) {
  if (file.type) {
    return file.type
  }
  const extension = file.name.split(".").pop().toLowerCase()
  if (TYPES_BY_EXTENSION[extension]) {
    return TYPES_BY_EXTENSION[extension]
  }
  return (acceptHint || "").startsWith("video/") ? "video/unknown" : "image/unknown"
}

function accepted(type, acceptedTypes) {
  const types = (acceptedTypes || "").split(",").filter(Boolean)
  return types.length === 0 || types.includes(type)
}

export async function mediaProblem(file, { maxVideoBytes, maxVideoSeconds, acceptedTypes, acceptHint, unusableImageMessage = "That image type can't be used. Take a photo instead." }) {
  const type = mediaType(file, acceptHint)
  if (type.startsWith("image/") && type !== "image/unknown" && !accepted(type, acceptedTypes)) {
    return unusableImageMessage
  }
  if (type.startsWith("image/")) {
    return null
  }
  if (!type.startsWith("video/")) {
    return "Only photos and videos can be uploaded."
  }
  if (file.size > maxVideoBytes) {
    return `Videos must be ${Math.round(maxVideoBytes / 1048576)} MB or smaller. Try a shorter clip.`
  }
  const duration = await videoDuration(file)
  if (duration > maxVideoSeconds) {
    return `Videos must be ${maxVideoSeconds} seconds or shorter. Try a shorter clip.`
  }
  return null
}

export function videoDuration(file) {
  return new Promise((resolve) => {
    const video = document.createElement("video")
    video.preload = "metadata"
    const finish = (duration) => {
      clearTimeout(timeout)
      URL.revokeObjectURL(video.src)
      resolve(Number.isFinite(duration) ? duration : 0)
    }
    const timeout = setTimeout(() => finish(0), 10000)
    video.onloadedmetadata = () => finish(video.duration)
    video.onerror = () => finish(0)
    video.src = URL.createObjectURL(file)
  })
}

export async function compressImage(file) {
  if (!file.type.startsWith("image/")) {
    return file
  }
  try {
    // compress.js never settles for an image the browser cannot decode, so decode it first and
    // fall back to uploading the original when that fails
    await createImageBitmap(file)
    const compress = new Compress({ maxWidth: 1920, maxHeight: 1920, quality: 0.75 })
    // compress.js re-encodes to the input's type, so label the input as JPEG to always upload JPEG
    const jpeg = new File([file], file.name.replace(/\.[^.]+$/, "") + ".jpg", { type: "image/jpeg" })
    return await compress.compress(jpeg)
  } catch (e) {
    return file
  }
}
