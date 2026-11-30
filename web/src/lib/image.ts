export interface Jpeg {
  bytes: Uint8Array;
  w: number;
  h: number;
  mime: "image/jpeg";
}

/** Downscale an image to a JPEG whose longest side is at most `max` px. */
export async function toJpeg(source: Blob, max = 2048, quality = 0.85): Promise<Jpeg> {
  const bitmap = await createImageBitmap(source);
  const scale = Math.min(1, max / Math.max(bitmap.width, bitmap.height));
  const w = Math.max(1, Math.round(bitmap.width * scale));
  const h = Math.max(1, Math.round(bitmap.height * scale));
  const canvas = document.createElement("canvas");
  canvas.width = w;
  canvas.height = h;
  canvas.getContext("2d")!.drawImage(bitmap, 0, 0, w, h);
  bitmap.close();
  const blob = await new Promise<Blob>((resolve, reject) =>
    canvas.toBlob((b) => (b ? resolve(b) : reject(new Error("Could not encode image"))), "image/jpeg", quality),
  );
  return { bytes: new Uint8Array(await blob.arrayBuffer()), w, h, mime: "image/jpeg" };
}

/** The full photo (2048 px) and its thumbnail (400 px), as the encrypted feed posts them. */
export async function photoPair(file: Blob): Promise<{ full: Jpeg; thumb: Jpeg }> {
  const full = await toJpeg(file, 2048);
  const thumb = await toJpeg(file, 400, 0.8);
  return { full, thumb };
}
