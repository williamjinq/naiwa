export interface CleanImage {
  bytes: Uint8Array;
  width: number;
  height: number;
  mime: string;
}

/** A picture's size, and its bytes without metadata (place, camera, comments). Null when it isn't a JPEG, PNG or WebP. */
export function stripImage(b: Uint8Array): CleanImage | null {
  const view = new DataView(b.buffer, b.byteOffset, b.byteLength);
  const tag = (at: number) => String.fromCharCode(...b.subarray(at, at + 4));
  const keep: Uint8Array[] = [];
  const done = (mime: string, width: number, height: number): CleanImage | null => {
    if (!(width > 0 && height > 0)) return null;
    const out = new Uint8Array(keep.reduce((n, p) => n + p.length, 0));
    keep.reduce((at, p) => (out.set(p, at), at + p.length), 0);
    return { bytes: out, mime, width, height };
  };
  try {
    if (b[0] === 0xff && b[1] === 0xd8) {
      let [width, height, at] = [0, 0, 2];
      keep.push(b.subarray(0, 2));
      while (b[at] === 0xff) {
        const marker = b[at + 1];
        if (marker === 0xff) {
          at++;
          continue;
        }
        if (marker === 0xda) {
          // The scan, up to the end of the picture: phones append whole other files after it.
          let end = at + 2;
          while (end < b.length && !(b[end] === 0xff && b[end + 1] === 0xd9)) end++;
          keep.push(b.subarray(at, end + 2));
          return done('image/jpeg', width, height);
        }
        const next = at + 2 + view.getUint16(at + 2);
        if (marker >= 0xc0 && marker <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(marker)) [height, width] = [view.getUint16(at + 5), view.getUint16(at + 7)];
        // APP0 is the plain header, APP14 the colour transform; the other APPn and comments are metadata.
        if (!(marker >= 0xe1 && marker <= 0xef && marker !== 0xee) && marker !== 0xfe) keep.push(b.subarray(at, next));
        at = next;
      }
      return null;
    }
    if (view.getUint32(0) === 0x89504e47) {
      keep.push(b.subarray(0, 8));
      for (let at = 8; at < b.length; ) {
        const [type, next] = [tag(at + 4), at + 12 + view.getUint32(at)];
        if (/^(IHDR|PLTE|IDAT|IEND|tRNS|gAMA|sRGB|cHRM|sBIT)$/.test(type)) keep.push(b.subarray(at, next));
        if (type === 'IEND') break;
        at = next;
      }
      return done('image/png', view.getUint32(16), view.getUint32(20));
    }
    if (tag(0) === 'RIFF' && tag(8) === 'WEBP') {
      let [width, height] = [0, 0];
      const head = b.slice(0, 12);
      keep.push(head);
      for (let at = 12; at + 8 <= b.length; ) {
        const [type, size] = [tag(at), view.getUint32(at + 4, true)];
        const part = b.slice(at, at + 8 + size + (size & 1));
        if (type === 'VP8X') {
          [width, height] = [1 + (view.getUint32(at + 12, true) & 0xffffff), 1 + (view.getUint32(at + 14, true) >>> 8)];
          part[8] &= ~0x0c; // no EXIF, no XMP
        } else if (type === 'VP8 ' && !width) [width, height] = [view.getUint16(at + 14, true) & 0x3fff, view.getUint16(at + 16, true) & 0x3fff];
        else if (type === 'VP8L' && !width) {
          const n = view.getUint32(at + 9, true);
          [width, height] = [1 + (n & 0x3fff), 1 + ((n >>> 14) & 0x3fff)];
        }
        if (type !== 'EXIF' && type !== 'XMP ') keep.push(part);
        at += 8 + size + (size & 1);
      }
      new DataView(head.buffer).setUint32(4, keep.reduce((n, p) => n + p.length, 0) - 8, true);
      return done('image/webp', width, height);
    }
  } catch {
    // Cut short or malformed.
  }
  return null;
}
