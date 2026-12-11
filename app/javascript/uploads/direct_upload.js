import { DirectUpload } from "@rails/activestorage"

function directUpload(file, url, onProgress) {
  const delegate = onProgress && {
    directUploadWillStoreFileWithXHR(xhr) {
      xhr.upload.addEventListener("progress", (event) => {
        if (event.lengthComputable) onProgress(event.loaded / event.total)
      })
    }
  }
  return new Promise((resolve, reject) => {
    new DirectUpload(file, url, delegate).create((error, blob) => {
      if (error) {
        reject(new Error(error))
      } else {
        resolve(blob)
      }
    })
  })
}

export async function uploadWithRetries(file, url, { attempts = 3, retryDelay = 1000, onProgress } = {}) {
  for (let attempt = 1; ; attempt++) {
    try {
      return await directUpload(file, url, onProgress)
    } catch (e) {
      if (attempt >= attempts) {
        throw e
      }
      await new Promise((resolve) => setTimeout(resolve, retryDelay * 2 ** (attempt - 1)))
    }
  }
}
