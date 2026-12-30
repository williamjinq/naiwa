/**
 * The clothes in the demo wardrobe, drawn for Naiwa: no photo, no product. Each is a 600×600 drawing on nothing.
 * One half is drawn and mirrored; filters give the cloth its grain and roundness.
 */
const M = (half: string) => `<g>${half}</g><g transform="matrix(-1 0 0 1 600 0)">${half}</g>`;
const p = (d: string, fill: string, more = '') => `<path d="${d}" fill="${fill}" ${more}/>`;
const line = (d: string, colour: string, width = 2, opacity = 0.5, more = '') => `<path d="${d}" fill="none" stroke="${colour}" stroke-width="${width}" stroke-opacity="${opacity}" stroke-linecap="round" stroke-linejoin="round" ${more}/>`;
const fold = (d: string, width = 14, opacity = 0.22, colour = '#000') => `<path d="${d}" fill="none" stroke="${colour}" stroke-width="${width}" stroke-opacity="${opacity}" stroke-linecap="round" filter="url(#soft)"/>`;
const button = (x: number, y: number, r: number, colour: string) => `<circle cx="${x}" cy="${y + 1.5}" r="${r}" fill="#000" opacity=".25"/><circle cx="${x}" cy="${y}" r="${r}" fill="${colour}"/><circle cx="${x}" cy="${y}" r="${r - 1.4}" fill="none" stroke="#000" stroke-opacity=".22"/><path d="M${x - 2} ${y - 2}l4 4M${x + 2} ${y - 2}l-4 4" stroke="#000" stroke-opacity=".5" stroke-width="1.1"/>`;

const DEFS = `<defs>
<filter id="soft" filterUnits="userSpaceOnUse" x="0" y="0" width="600" height="600"><feGaussianBlur stdDeviation="7"/></filter>
<filter id="softer" filterUnits="userSpaceOnUse" x="0" y="0" width="600" height="600"><feGaussianBlur stdDeviation="13"/></filter>
${[['wool', '.55', 0.34, 3], ['felt', '.9', 0.2, 2], ['smooth', '.03 .015', 0.12, 3], ['denim', '1.1 .55', 0.36, 2], ['leather', '.7', 0.32, 3]]
  .map(
    ([id, f, a, o]) => `<filter id="${id}" x="-5%" y="-5%" width="110%" height="110%" color-interpolation-filters="sRGB">
<feTurbulence type="fractalNoise" baseFrequency="${f}" numOctaves="${o}" seed="7" result="n"/><feColorMatrix in="n" values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  ${a} ${a} ${a} 0 ${-Number(a) * 1.25}" result="g"/><feComposite in="g" in2="SourceAlpha" operator="in" result="grain"/>
<feComponentTransfer in="SourceAlpha" result="inv"><feFuncA type="table" tableValues="1 0"/></feComponentTransfer>
<feGaussianBlur in="inv" stdDeviation="16" result="b1"/><feOffset in="b1" dx="-7" dy="-9" result="o1"/><feComposite in="o1" in2="SourceAlpha" operator="in" result="s1"/><feColorMatrix in="s1" values="0 0 0 0 .06 0 0 0 0 .05 0 0 0 0 .08 0 0 0 .42 0" result="shade"/>
<feGaussianBlur in="inv" stdDeviation="5" result="b2"/><feOffset in="b2" dx="5" dy="6" result="o2"/><feComposite in="o2" in2="SourceAlpha" operator="in" result="s2"/><feColorMatrix in="s2" values="0 0 0 0 1 0 0 0 0 1 0 0 0 0 1 0 0 0 .3 0" result="light"/>
<feMerge><feMergeNode in="SourceGraphic"/><feMergeNode in="grain"/><feMergeNode in="light"/><feMergeNode in="shade"/></feMerge></filter>`,
  )
  .join('')}
<pattern id="rib" width="6" height="6" patternUnits="userSpaceOnUse"><path d="M1.5 0v6" stroke="#000" stroke-opacity=".28" stroke-width="2"/><path d="M4.5 0v6" stroke="#fff" stroke-opacity=".22" stroke-width="1.5"/></pattern>
<pattern id="stitch" width="7" height="6" patternUnits="userSpaceOnUse"><path d="M0 1l3.5 3.5L7 1" fill="none" stroke="#000" stroke-opacity=".13" stroke-width="1.5"/></pattern>
<pattern id="chunky" width="17" height="13" patternUnits="userSpaceOnUse"><path d="M1 1.5l7.5 7.5L16 1.5" fill="none" stroke="#8a714a" stroke-opacity=".36" stroke-width="3.2" stroke-linecap="round"/><path d="M1 5l7.5 7.5L16 5" fill="none" stroke="#fff" stroke-opacity=".6" stroke-width="2.4" stroke-linecap="round"/></pattern>
<pattern id="twill" width="5" height="5" patternUnits="userSpaceOnUse" patternTransform="rotate(28)"><path d="M0 0v5" stroke="#fff" stroke-opacity=".16" stroke-width="1.6"/></pattern>
<pattern id="mesh" width="8" height="8" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><circle cx="4" cy="4" r="1.7" fill="#5d646c" fill-opacity=".5"/></pattern>
<pattern id="cord" width="9" height="9" patternUnits="userSpaceOnUse"><path d="M2 0v9" stroke="#000" stroke-opacity=".3" stroke-width="3"/><path d="M6.5 0v9" stroke="#fff" stroke-opacity=".17" stroke-width="3"/></pattern>
<linearGradient id="cuff" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stop-color="#000" stop-opacity=".22"/><stop offset="1" stop-color="#000" stop-opacity="0"/></linearGradient>
</defs>`;

const cloth = (filter: string, inner: string) => `<g filter="url(#${filter})">${inner}</g>`;
const both = (d: string, a: string, b: string) => p(d, a) + p(d, b);

function coat(): string {
  const [base, dark] = ['#c0ad95', '#a8947b'];
  const sleeve = 'M196 92C168 104 152 128 145 170L108 372C106 384 112 390 124 392L160 398C171 399 177 394 179 383L214 210Z';
  const body = 'M262 44C240 60 214 78 196 92C190 160 188 260 180 372C175 450 170 510 166 556C166 566 172 570 182 571C222 575 262 576 302 576V60Z';
  return cloth('felt', p('M262 44Q300 34 338 44L346 120H254Z', '#7d6b57') + M(p(sleeve, dark) + line('M112 366L176 380', '#5e4e3d', 2, 0.45)) + M(p(body, base)))
    + M(fold('M206 130Q200 260 188 400', 16, 0.2) + fold('M238 300Q230 430 220 560', 18, 0.12) + fold('M160 160Q146 260 136 370', 12, 0.18) + fold('M262 330Q262 450 256 560', 16, 0.14, '#fff'))
    + cloth('felt', M(p('M262 44C250 54 238 64 230 74L214 150L236 164L228 180L299 306V214C284 160 268 100 262 44Z', '#b7a38a')))
    + M(line('M230 74L214 150L236 164L228 180L298 306', '#5b4b39', 2.4, 0.55) + line('M262 44C268 100 284 160 299 214', '#4b3d2e', 2.4, 0.5) + line('M196 352L252 344L254 358L198 366Z', '#5b4b39', 2, 0.55))
    + line('M299 306Q301 440 300 574', '#4b3d2e', 2.6, 0.6) + fold('M306 320V570', 9, 0.25) + button(316, 330, 8.5, '#6e5a45') + button(316, 402, 8.5, '#6e5a45') + button(316, 474, 8.5, '#6e5a45');
}

function knit(): string {
  const base = '#a0a2a6';
  const sleeve = 'M190 130C150 146 130 180 120 236L84 452C82 466 86 474 98 477L132 484C146 486 152 480 155 468L206 300Z';
  const body = 'M246 92C224 108 206 120 190 130C186 200 192 300 188 420C187 450 188 470 192 484C226 492 264 494 302 494V120Z';
  return cloth('wool', p('M244 92Q300 74 356 92L346 140Q300 164 254 140Z', '#5f6165') + M(both(sleeve, '#97999d', 'url(#stitch)')) + M(both(body, base, 'url(#stitch)')))
    + M(fold('M212 200Q206 320 206 440', 16, 0.2) + fold('M140 230Q124 330 108 440', 13, 0.2) + fold('M262 260Q256 380 262 470', 18, 0.1, '#fff') + fold('M196 150Q214 200 208 280', 9, 0.32))
    + cloth('wool', M(both('M188 456C187 470 188 480 192 490C226 499 264 501 302 501V464C264 464 224 462 188 456Z', '#8f9195', 'url(#rib)') + both('M90 436L83 470C82 480 86 486 96 488L134 495C146 497 152 491 155 480L163 452Z', '#8f9195', 'url(#rib)')) + both('M244 92C254 134 276 152 300 152C324 152 346 134 356 92L342 86C334 118 320 132 300 132C280 132 266 118 258 86Z', '#8f9195', 'url(#rib)'));
}

function tee(): string {
  const base = '#f1ede4';
  const sleeve = 'M200 104C164 118 134 148 110 196L82 252C78 262 82 268 90 272L148 298C158 302 164 298 168 290L206 226Z';
  const body = 'M250 80C232 90 216 98 200 104C202 200 204 330 196 492C196 502 202 506 210 507C240 511 270 512 302 512V120Z';
  const stripes = (from: number, to: number) => Array.from({ length: Math.floor((to - from) / 34) }, (_, i) => `<path d="M60 ${from + i * 34}H540" stroke="#2b3a55" stroke-width="11"/>`).join('');
  return `<clipPath id="tb"><path d="${body}"/><path d="${body}" transform="matrix(-1 0 0 1 600 0)"/></clipPath><clipPath id="ts"><path d="${sleeve}"/></clipPath>`
    + cloth('felt', p('M250 80Q300 66 350 80L342 116Q300 146 258 116Z', '#b9b4a7') + M(p(sleeve, base) + `<g clip-path="url(#ts)"><g transform="rotate(-62 140 200)">${stripes(110, 330)}</g></g>`) + p(`${body}`, base) + p(body, base, 'transform="matrix(-1 0 0 1 600 0)"') + `<g clip-path="url(#tb)">${stripes(176, 490)}</g>`
      + p('M250 80C258 120 278 138 300 138C322 138 342 120 350 80L338 76C330 108 318 122 300 122C282 122 270 108 262 76Z', '#e6e1d5'))
    + M(fold('M216 200Q214 340 212 480', 16, 0.16) + fold('M200 120Q212 170 208 230', 8, 0.28) + fold('M262 300Q256 400 262 500', 16, 0.08)) + line('M198 494Q300 508 402 494', '#6f6a5c', 1.6, 0.5, 'stroke-dasharray="5 4"');
}

function trousers(base: string, dark: string, filter: string, over: string, detail: string): string {
  const leg = 'M206 44C200 130 186 300 178 552C178 562 184 566 194 567L268 571C278 571 283 567 284 557L303 232V44Z';
  return cloth(filter, p('M206 44Q300 34 394 44V70H206Z', dark) + M(over ? both(leg, base, over) : p(leg, base)))
    + M(fold('M202 170Q196 350 192 550', 15, 0.24) + fold('M250 240Q240 400 234 556', 24, 0.13, '#fff') + fold('M290 236Q276 400 272 556', 13, 0.3) + fold('M296 210Q262 226 226 214', 8, 0.2)) + line('M300 84V236', '#000', 2.4, 0.45) + detail;
}

const jeans = () =>
  trousers('#4c6f9c', '#28405f', 'denim', 'url(#twill)', M(line('M206 72H300', '#d7a45c', 2, 0.8, 'stroke-dasharray="6 4"') + line('M206 48Q250 44 300 43', '#d7a45c', 1.6, 0.7, 'stroke-dasharray="6 4"') + line('M214 72C220 104 238 116 266 118L270 72', '#1c2f4a', 2.6, 0.6) + line('M210 76C218 110 238 122 262 124', '#d7a45c', 1.6, 0.75, 'stroke-dasharray="6 4"') + line('M180 550L283 556', '#d7a45c', 1.8, 0.7, 'stroke-dasharray="6 4"') + line('M200 130Q188 330 180 548', '#d7a45c', 1.5, 0.4, 'stroke-dasharray="6 5"') + p('M236 40h9v36h-9z', '#3e5f8a')) + line('M312 78V176Q312 206 300 222', '#d7a45c', 1.8, 0.8, 'stroke-dasharray="6 4"') + button(301, 58, 6.5, '#b98a4e'));
const slacks = () => trousers('#2a2a2e', '#131316', 'felt', '', M(line('M206 74H300', '#000', 2.6, 0.7) + line('M212 80L236 150', '#000', 2.6, 0.7) + line('M250 78Q240 320 230 560', '#6d6d76', 2.2, 0.55) + p('M232 40h9v38h-9z', '#202024')) + button(301, 58, 5.5, '#0c0c0e'));

function skirt(): string {
  const half = 'M222 92C206 200 168 360 128 498C126 508 130 513 140 515C194 524 248 528 302 528V92Z';
  return cloth('felt', p('M222 82Q300 72 378 82V104H222Z', '#4d3324') + M(both(half, '#7c5138', 'url(#cord)')) + M(p('M220 82Q260 78 302 77V112H217Z', '#6d4630')))
    + M(fold('M238 140Q214 330 176 510', 18, 0.24) + fold('M272 140Q262 330 246 516', 14, 0.18) + fold('M256 140Q240 320 212 510', 12, 0.12, '#fff')) + line('M300 112V526', '#2f1d12', 2.6, 0.6) + [140, 206, 272, 338, 404, 470].map((y) => button(311, y, 7.5, '#d2b48c')).join('') + button(311, 95, 7.5, '#d2b48c');
}

function cardigan(): string {
  const base = '#ede2cc';
  const sleeve = 'M188 128C146 146 122 186 110 250L78 448C74 474 84 488 104 492L134 498C152 500 162 490 165 474L206 300Z';
  const body = 'M238 88C220 104 204 118 188 128C184 210 190 310 184 430C182 466 186 480 192 492C226 500 262 502 302 502V256C278 220 254 160 238 88Z';
  return cloth('wool', p('M238 88Q300 70 362 88L330 220L300 262L270 220Z', '#b8a888') + M(both(sleeve, '#e6dac2', 'url(#chunky)')) + M(both(body, base, 'url(#chunky)')))
    + M(fold('M210 200Q204 330 204 450', 16, 0.17) + fold('M136 240Q116 340 104 440', 13, 0.17) + fold('M194 150Q212 200 206 290', 9, 0.28))
    + cloth('wool', M(both('M184 452C182 474 186 486 192 498C226 507 262 509 302 509V464C262 464 220 460 184 452Z', '#e2d5ba', 'url(#rib)') + both('M84 446L78 474C76 490 86 500 104 503L138 509C154 511 162 502 165 488L170 460Z', '#e2d5ba', 'url(#rib)')) + M(both('M238 88C250 156 276 222 302 258V502H286V272C258 230 234 170 224 100Z', '#e2d5ba', 'url(#rib)')))
    + line('M301 260V506', '#7d6a48', 2.4, 0.55) + [286, 334, 382, 430, 478].map((y) => button(301, y, 8.5, '#a98557')).join('');
}

function puffer(): string {
  const base = '#f2ecdd';
  const quilt = (x0: number, y0: number, x1: number, y1: number, bow: number) => fold(`M${x0} ${y0 + 5}Q${(x0 + x1) / 2} ${(y0 + y1) / 2 + bow + 5} ${x1} ${y1 + 5}`, 13, 0.3, '#75694f') + line(`M${x0} ${y0}Q${(x0 + x1) / 2} ${(y0 + y1) / 2 + bow} ${x1} ${y1}`, '#8c7f64', 2.4, 0.75) + fold(`M${x0 + 8} ${y0 + 26}Q${(x0 + x1) / 2} ${(y0 + y1) / 2 + bow + 28} ${x1} ${y1 + 26}`, 11, 0.75, '#fff');
  const sleeve = 'M190 150C146 158 118 188 104 236C84 296 62 360 58 420C56 444 64 456 82 462L112 470C130 474 142 466 148 448C162 392 186 340 208 300Z';
  const body = 'M232 130C214 138 202 144 190 150C176 190 182 230 178 270C174 320 178 360 184 398C190 410 200 414 214 415C244 418 272 419 302 419V120Z';
  return cloth('smooth', M(p(sleeve, '#ece5d4')) + M(p(body, base)))
    + `<clipPath id="pf"><path d="${sleeve}"/><path d="${body}"/></clipPath>` + M('<g clip-path="url(#pf)">' + quilt(184, 208, 300, 214, 8) + quilt(180, 276, 300, 284, 8) + quilt(180, 344, 300, 352, 8) + quilt(112, 224, 204, 252, 6) + quilt(88, 290, 186, 326, 6) + quilt(68, 356, 160, 394, 6) + fold('M192 160Q206 220 200 300', 9, 0.32, '#6a5f48') + '</g>')
    + cloth('smooth', M(p('M222 74C214 100 216 126 232 146C254 158 278 162 302 162V66C272 64 244 66 222 74Z', '#efe8d8')) + M(p('M58 414C56 446 64 460 82 466L112 474C130 478 142 470 149 450L150 436Z', '#ddd4bf')) + M(p('M181 384C182 400 188 412 200 417C234 423 268 424 302 424V396C262 396 220 394 181 384Z', '#ddd4bf')))
    + M(quilt(222, 110, 300, 116, 6)) + line('M300 68V422', '#7f7257', 4, 0.8) + line('M300 68V422', '#fff', 1.4, 0.8, 'stroke-dasharray="3 3"') + p('M296 84h8v22a4 4 0 0 1-8 0z', '#8f8265');
}

function shell(): string {
  const base = '#616872';
  const sleeve = 'M196 176C152 190 126 222 112 276L76 470C74 484 78 492 90 495L128 502C142 504 149 498 152 486L208 320Z';
  const body = 'M240 154C224 164 210 170 196 176C190 260 194 380 186 520C186 530 191 535 200 536C234 541 268 542 302 542V170Z';
  return cloth('smooth', M(p(sleeve, '#565d66')) + M(p(body, base)))
    + M(fold('M212 230Q206 380 202 520', 17, 0.3) + fold('M136 270Q116 370 104 474', 13, 0.28) + fold('M258 260Q252 400 256 530', 18, 0.13, '#fff') + fold('M200 190Q216 240 208 320', 9, 0.4))
    + cloth('smooth', p('M300 34C246 34 214 70 214 118C214 146 226 166 246 178L300 200L354 178C374 166 386 146 386 118C386 70 354 34 300 34Z', '#69707a') + p('M300 62C264 62 242 88 242 120C242 146 260 166 300 190C340 166 358 146 358 120C358 88 336 62 300 62Z', '#33383f'))
    + M(line('M214 120C216 80 246 46 300 44', '#23272c', 2, 0.5) + line('M206 226L300 236', '#23272c', 2.4, 0.5) + line('M240 370L218 460', '#1f2327', 5, 0.7) + line('M240 370L218 460', '#aab1ba', 1.4, 0.8) + line('M82 462L150 476', '#23272c', 2.4, 0.5) + line('M189 516Q246 524 300 524', '#23272c', 2, 0.45)) + line('M300 190V540', '#1c2024', 6, 0.75) + line('M300 190V540', '#b3bac2', 1.8, 0.8, 'stroke-dasharray="3 3"') + M(line('M268 172Q262 200 266 232', '#d6dadf', 3, 0.9) + p('M262 230h8v14h-8z', '#1f2327'));
}

function scarf(): string {
  const strand = Array.from({ length: 34 }, (_, i) => { const x = 152 + i * 8.9; return line(`M${x} 440q${(i % 3) - 1} 40 ${((i * 7) % 5) - 2} ${78 + ((i * 5) % 9)}`, i % 2 ? '#b89f7e' : '#cdb795', 5.4, 1); }).join('');
  return strand + fold('M150 446H450', 8, 0.35) + cloth('wool', both('M148 78C148 66 156 60 168 60H436C448 60 454 66 454 78L456 440C350 450 246 450 146 440Z', '#cdb797', 'url(#stitch)') + both('M148 78C148 66 156 60 168 60H436C448 60 454 66 454 78L454 262C350 272 246 272 148 262Z', '#d6c2a4', 'url(#stitch)'))
    + fold('M150 270Q300 282 454 270', 11, 0.32) + fold('M210 80Q204 170 212 256', 18, 0.09) + fold('M380 80Q388 170 380 256', 18, 0.09) + fold('M260 290Q254 360 262 436', 18, 0.1) + [404, 418].map((y) => line(`M148 ${y}Q300 ${y + 9} 455 ${y}`, '#8d7452', 3, 0.35)).join('');
}

function shoe(kind: 'runner' | 'hiker'): string {
  const r = kind === 'runner';
  const c = r ? { sole: '#dfe2e6', edge: '#aeb4bb', upper: '#cfd3d8', toe: '#e7e9ec', over: '#a2a9b1', lace: '#f7f8f9', in: '#7e858d', pull: '#8d949c' } : { sole: '#2b2523', edge: '#171312', upper: '#6d4a35', toe: '#38302c', over: '#553726', lace: '#2a1f19', in: '#2d211b', pull: '#8a6248' };
  const outline = 'M150 40C112 40 88 82 82 142C78 196 90 240 90 292C90 344 72 392 76 452C80 516 112 560 152 560C194 560 222 518 226 452C230 388 216 346 218 292C220 240 232 190 224 138C216 80 190 40 150 40Z';
  const upper = 'M151 56C122 56 104 92 99 146C96 196 108 240 108 292C108 346 92 394 94 450C98 506 122 542 152 542C184 542 206 506 208 450C210 392 198 344 200 292C202 240 214 192 208 142C202 90 182 56 151 56Z';
  const lugs = r ? '' : Array.from({ length: 11 }, (_, i) => `<rect x="${i % 2 ? 76 : 79}" y="${86 + i * 42}" width="150" height="22" rx="8" fill="#1d1816"/>`).join('');
  const laces = Array.from({ length: 6 }, (_, i) => { const y = 206 + i * 27; const w = 30 - i * 0.8; return `<path d="M${153 - w} ${y}Q153 ${y + 12} ${153 + w} ${y - 3}" stroke="#000" stroke-opacity=".28" stroke-width="10" fill="none" stroke-linecap="round" transform="translate(0 3)"/><path d="M${153 - w} ${y}Q153 ${y + 12} ${153 + w} ${y - 3}" stroke="${c.lace}" stroke-width="8" fill="none" stroke-linecap="round"/>${[-1, 1].map((s) => `<circle cx="${153 + s * (w + 5)}" cy="${y - 1}" r="4" fill="${r ? '#6c737b' : '#c79d5f'}"/>`).join('')}`; }).join('');
  return cloth(r ? 'smooth' : 'leather', lugs + p(outline, c.sole)) + line(outline, c.edge, 3, 0.8)
    + cloth(r ? 'smooth' : 'leather', p(upper, c.upper) + (r ? p(upper, 'url(#mesh)') : '')) + `<clipPath id="u${kind}"><path d="${upper}"/></clipPath><g clip-path="url(#u${kind})">`
    + cloth(r ? 'smooth' : 'leather', p(r ? 'M96 150C100 90 122 56 151 56C182 56 204 90 210 146C196 112 178 96 152 96C126 96 108 114 96 150Z' : 'M90 176C96 90 122 50 151 50C182 50 208 90 214 172C196 134 178 122 152 122C126 122 108 136 90 176Z', c.toe))
    + cloth(r ? 'smooth' : 'leather', p('M92 200C116 230 118 300 110 372L88 420Z', c.over) + p('M214 196C190 230 188 300 196 372L216 420Z', c.over)) + (r ? line('M98 178C122 214 124 300 108 396', '#fff', 5, 0.9) + line('M208 176C184 214 182 300 198 396', '#fff', 5, 0.9) : line('M100 190C122 226 124 300 108 390', '#c79d5f', 1.8, 0.8, 'stroke-dasharray="5 4"') + line('M206 188C184 226 182 300 198 390', '#c79d5f', 1.8, 0.8, 'stroke-dasharray="5 4"')) + '</g>'
    + cloth('smooth', p('M126 176C124 260 116 320 118 380H188C190 320 180 260 180 174C164 164 142 166 126 176Z', r ? '#dfe2e5' : '#5e3f2d')) + laces
    + cloth('smooth', p('M151 372C122 372 108 402 110 446C112 492 130 522 152 522C174 522 192 492 194 446C196 402 180 372 151 372Z', c.in)) + p('M151 392C130 392 122 416 123 448C124 482 136 504 152 504C168 504 180 482 181 448C182 416 172 392 151 392Z', '#000', 'opacity=".35" filter="url(#soft)"') + line('M112 446C110 402 122 374 151 373C180 374 194 402 192 446', r ? '#f2f3f5' : '#7d5842', 6, 0.9)
    + p('M141 512h22v34a6 6 0 0 1-6 6h-10a6 6 0 0 1-6-6z', c.pull);
}
const pair = (kind: 'runner' | 'hiker') => `<g transform="translate(54 0)">${shoe(kind)}</g><g transform="matrix(-1 0 0 1 546 0)">${shoe(kind).replaceAll(`u${kind}`, `v${kind}`)}</g>`;

export const GARMENTS: Record<string, string> = Object.fromEntries(
  Object.entries({ img_demo00coat: coat(), img_demo00knit: knit(), img_demo0jeans: jeans(), img_demo0scarf: scarf(), img_demo0shell: shell(), img_democardig: cardigan(), img_demorunner: pair('runner'), img_demopuffer: puffer(), img_demoslacks: slacks(), img_demo0hiker: pair('hiker'), img_demo000tee: tee(), img_demo0skirt: skirt() }).map(([id, art]) => [id, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 600 600" width="600" height="600">${DEFS}${art}</svg>`]),
);
