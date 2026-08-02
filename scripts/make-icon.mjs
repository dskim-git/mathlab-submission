/**
 * app/icon.svg → scripts/MathLab.ico 변환.
 *
 * 휴대용 패키지의 실행 바로가기(MathLab 실행.lnk)가 쓸 아이콘을 만든다.
 * Windows 바로가기는 SVG 를 읽지 못하므로 여러 해상도를 담은 .ico 가 필요하다.
 *
 * sharp 는 next 가 함께 설치하는 패키지라 별도 설치 없이 쓸 수 있다.
 * (직접 의존성이 아니므로, next 를 크게 올린 뒤에는 동작을 한 번 확인할 것.)
 *
 * 실행:
 *   node scripts/make-icon.mjs
 */

import { readFile, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import sharp from "sharp";

const scriptDir = dirname(fileURLToPath(import.meta.url));
const projectRoot = join(scriptDir, "..");

const SOURCE = join(projectRoot, "app", "icon.svg");
const TARGET = join(scriptDir, "MathLab.ico");

// 작업 표시줄·바탕화면·파일 탐색기가 각각 다른 크기를 골라 쓴다.
const SIZES = [16, 24, 32, 48, 64, 128, 256];

/**
 * ICO 컨테이너를 조립한다.
 * Vista 이후 ICO 는 PNG 를 그대로 담을 수 있어서 BMP 로 바꿀 필요가 없다.
 */
function buildIco(images) {
  const header = Buffer.alloc(6);
  header.writeUInt16LE(0, 0); // reserved
  header.writeUInt16LE(1, 2); // type: 1 = icon
  header.writeUInt16LE(images.length, 4);

  const entries = [];
  // 헤더(6) + 디렉터리 엔트리(16 × N) 다음부터 이미지 데이터가 시작된다.
  let offset = 6 + images.length * 16;

  for (const { size, data } of images) {
    const entry = Buffer.alloc(16);
    // 256 은 1바이트에 담을 수 없어 0 으로 표기하는 것이 규격이다.
    entry.writeUInt8(size >= 256 ? 0 : size, 0); // width
    entry.writeUInt8(size >= 256 ? 0 : size, 1); // height
    entry.writeUInt8(0, 2);                      // palette 없음
    entry.writeUInt8(0, 3);                      // reserved
    entry.writeUInt16LE(1, 4);                   // color planes
    entry.writeUInt16LE(32, 6);                  // bits per pixel
    entry.writeUInt32LE(data.length, 8);
    entry.writeUInt32LE(offset, 12);
    entries.push(entry);
    offset += data.length;
  }

  return Buffer.concat([header, ...entries, ...images.map((i) => i.data)]);
}

const svg = await readFile(SOURCE);

const images = [];
for (const size of SIZES) {
  const data = await sharp(svg, { density: 384 })
    .resize(size, size, { fit: "contain", background: { r: 0, g: 0, b: 0, alpha: 0 } })
    .png({ compressionLevel: 9 })
    .toBuffer();
  images.push({ size, data });
}

const ico = buildIco(images);
await writeFile(TARGET, ico);

console.log(`생성: ${TARGET}`);
console.log(`  크기: ${ico.length.toLocaleString()} bytes`);
console.log(`  해상도: ${SIZES.join(", ")}`);
