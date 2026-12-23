export const MIN_ZOOM_SCALE = 0.2;
export const MAX_ZOOM_SCALE = 4.0;
export const DRAG_THRESHOLD_PX = 4;

// Capture the Webview's CSP nonce at script load time (before currentScript clears).
const LOADED_CSP_NONCE: string | undefined =
  typeof document !== 'undefined'
    ? ((document.currentScript as HTMLScriptElement | null)?.nonce ||
        document.querySelector<HTMLStyleElement>('style')?.nonce ||
        undefined)
    : undefined;

export function getDocumentCspNonce(): string | undefined {
  if (LOADED_CSP_NONCE) return LOADED_CSP_NONCE;
  if (typeof document === 'undefined') return undefined;
  return document.querySelector<HTMLStyleElement>('style')?.nonce || undefined;
}

/**
 * Normalizes a heatmap intensity into CSS level `1..4`.
 *
 * `petitparser_tools` static analysis emits discrete integer buckets `1..4`, while
 * fractional `(0, 1)` inputs are also scaled into `1..4` defensively.
 */
export function computeHeatmapLevel(intensity: number): 1 | 2 | 3 | 4 {
  if (!Number.isFinite(intensity) || intensity <= 0) return 1;
  if (intensity < 1) {
    return Math.min(4, Math.max(1, Math.ceil(intensity * 4))) as 1 | 2 | 3 | 4;
  }
  return Math.min(4, Math.max(1, Math.round(intensity))) as 1 | 2 | 3 | 4;
}

export type SvgClickAction<TSpan> =
  | { kind: 'jumpToRule'; ruleName: string; fallbackSpan?: TSpan }
  | { kind: 'jumpToSpan'; span: TSpan }
  | null;

/**
 * Pure click-routing helper for Railroad & Dependency Graph SVGs:
 * - If the clicked `[data-origin-id]` element ITSELF declares `data-rule`
 *   (non-terminal boxes, rule headings, Dependency Graph nodes), emit
 *   `jumpToRule` with an optional fallback span so the view drills into /
 *   focuses that rule AND reveals its Dart declaration.
 * - If the clicked `[data-origin-id]` element does NOT declare `data-rule`
 *   (terminal boxes nested inside an All-Rules `g.pp-rr-rule-section`), emit
 *   `jumpToSpan` to jump directly to the exact terminal expression in Dart.
 */
export function resolveSvgClickAction<TSpan>(params: {
  originId?: string | null;
  originElementRule?: string | null;
  ancestorRule?: string | null;
  originSpans: Record<string, TSpan>;
}): SvgClickAction<TSpan> {
  const { originId, originElementRule, ancestorRule, originSpans } = params;
  const matchedSpan = originId ? originSpans[originId] : undefined;

  if (originElementRule) {
    return {
      kind: 'jumpToRule',
      ruleName: originElementRule,
      fallbackSpan: matchedSpan,
    };
  }
  if (matchedSpan) {
    return { kind: 'jumpToSpan', span: matchedSpan };
  }
  if (ancestorRule) {
    return { kind: 'jumpToRule', ruleName: ancestorRule };
  }
  return null;
}

/**
 * Defense-in-depth sanitization of CSS text inside embedded SVG `<style>` tags.
 */
export function sanitizeSvgStyleText(cssText: string): string {
  return cssText
    .replace(/@import\b[^;]*;?/gi, '')
    .replace(/url\s*\(\s*(['"]?)\s*javascript:[^)]*\)/gi, 'none');
}

export interface AnchoredZoomResult {
  scale: number;
  scrollLeft: number;
  scrollTop: number;
}

export function clampScale(scale: number): number {
  return Math.min(MAX_ZOOM_SCALE, Math.max(MIN_ZOOM_SCALE, scale));
}

export interface ScrollRectLike {
  left: number;
  top: number;
  width: number;
  height: number;
}

export interface ComputedCanvasScroll {
  scrollLeft: number;
  scrollTop: number;
  shouldScroll: boolean;
}

/**
 * Pure scroll-target calculator for Railroad and Dependency Graph viewports:
 * - `horizontal: 'start'` (Railroad) always aligns `scrollLeft` to `0` so the
 *   beginning of the parser definition stays visible, while centering vertically.
 * - `horizontal: 'nearest'` (Dependencies) leaves the viewport untouched when
 *   the element is already visible (within `margin` px), and otherwise centers
 *   the element inside the viewport.
 */
export function computeHorizontalAlignedScroll(params: {
  viewportRect: ScrollRectLike;
  elementRect: ScrollRectLike;
  scrollLeft: number;
  scrollTop: number;
  horizontal: 'start' | 'nearest';
  margin?: number;
}): ComputedCanvasScroll {
  const { viewportRect, elementRect, scrollLeft, scrollTop, horizontal } =
    params;
  const margin = params.margin ?? 16;

  if (horizontal === 'start') {
    const centeredTop = Math.max(
      0,
      scrollTop +
        (elementRect.top - viewportRect.top) -
        (viewportRect.height - elementRect.height) / 2,
    );
    return {
      scrollLeft: 0,
      scrollTop: centeredTop,
      shouldScroll: true,
    };
  }

  const elRight = elementRect.left + elementRect.width;
  const elBottom = elementRect.top + elementRect.height;
  const vpRight = viewportRect.left + viewportRect.width;
  const vpBottom = viewportRect.top + viewportRect.height;

  const isHorizontallyVisible =
    elementRect.left >= viewportRect.left + margin &&
    elRight <= vpRight - margin;
  const isVerticallyVisible =
    elementRect.top >= viewportRect.top + margin &&
    elBottom <= vpBottom - margin;

  if (isHorizontallyVisible && isVerticallyVisible) {
    return { scrollLeft, scrollTop, shouldScroll: false };
  }

  const centeredLeft = Math.max(
    0,
    scrollLeft +
      (elementRect.left - viewportRect.left) -
      (viewportRect.width - elementRect.width) / 2,
  );
  const centeredTop = Math.max(
    0,
    scrollTop +
      (elementRect.top - viewportRect.top) -
      (viewportRect.height - elementRect.height) / 2,
  );

  return {
    scrollLeft: centeredLeft,
    scrollTop: centeredTop,
    shouldScroll: true,
  };
}

/**
 * Scrolls `element` inside `viewport` using either left-aligned mode (Railroad)
 * or scroll-into-view-if-needed mode (Dependencies).
 */
export function scrollElementInCanvas(
  viewport: HTMLElement,
  element: Element,
  mode: 'left-aligned' | 'if-needed',
): void {
  const vpRect =
    typeof viewport.getBoundingClientRect === 'function'
      ? viewport.getBoundingClientRect()
      : null;
  const elRect =
    typeof element.getBoundingClientRect === 'function'
      ? element.getBoundingClientRect()
      : null;

  if (vpRect && elRect && vpRect.width > 0 && vpRect.height > 0) {
    const target = computeHorizontalAlignedScroll({
      viewportRect: vpRect,
      elementRect: elRect,
      scrollLeft: viewport.scrollLeft ?? 0,
      scrollTop: viewport.scrollTop ?? 0,
      horizontal: mode === 'left-aligned' ? 'start' : 'nearest',
    });
    if (!target.shouldScroll) return;
    if (typeof viewport.scrollTo === 'function') {
      viewport.scrollTo({
        left: target.scrollLeft,
        top: target.scrollTop,
        behavior: 'smooth',
      });
      return;
    }
    viewport.scrollLeft = target.scrollLeft;
    viewport.scrollTop = target.scrollTop;
    return;
  }

  if (typeof element.scrollIntoView === 'function') {
    element.scrollIntoView({
      behavior: 'smooth',
      block: mode === 'left-aligned' ? 'center' : 'nearest',
      inline: mode === 'left-aligned' ? 'start' : 'nearest',
    });
  }
  if (mode === 'left-aligned') {
    viewport.scrollLeft = 0;
  }
}

export function shouldStartDrag(dx: number, dy: number): boolean {
  return Math.hypot(dx, dy) >= DRAG_THRESHOLD_PX;
}

/**
 * Computes new scroll offsets so the point under `(anchorX, anchorY)` in the
 * viewport stays anchored under the pointer when scaling from `oldScale` to
 * `targetScale`.
 */
export function computeAnchoredZoom(params: {
  oldScale: number;
  targetScale: number;
  scrollLeft: number;
  scrollTop: number;
  anchorX: number;
  anchorY: number;
}): AnchoredZoomResult {
  const scale = clampScale(params.targetScale);
  if (scale === params.oldScale || params.oldScale <= 0) {
    return {
      scale,
      scrollLeft: params.scrollLeft,
      scrollTop: params.scrollTop,
    };
  }
  const ratio = scale / params.oldScale;
  return {
    scale,
    scrollLeft: Math.max(
      0,
      (params.scrollLeft + params.anchorX) * ratio - params.anchorX,
    ),
    scrollTop: Math.max(
      0,
      (params.scrollTop + params.anchorY) * ratio - params.anchorY,
    ),
  };
}

/**
 * Safely parses an SVG string using `DOMParser` (`image/svg+xml`), strips
 * disallowed elements (`<script>`, `<foreignObject>`) and inline `on*`
 * event-handler attributes, and stamps the Webview's CSP `nonce` onto embedded
 * `<style>` elements so strict `style-src 'nonce-...'` policies allow the
 * theme-aware `--pp-*` SVG rules to apply in Chromium/Electron.
 */
export function parseSafeSvgElement(
  svgMarkup: string,
  cspNonce: string | undefined = getDocumentCspNonce(),
): SVGSVGElement | null {
  const parser = new DOMParser();
  const doc = parser.parseFromString(svgMarkup, 'image/svg+xml');
  if (doc.querySelector('parsererror')) {
    return null;
  }
  const root = doc.documentElement;
  if (!root || root.tagName.toLowerCase() !== 'svg') {
    return null;
  }

  for (const dangerous of Array.from(
    root.querySelectorAll('script, foreignObject, iframe, object, embed'),
  )) {
    dangerous.remove();
  }

  for (const styleEl of Array.from(root.querySelectorAll('style'))) {
    styleEl.textContent = sanitizeSvgStyleText(styleEl.textContent ?? '');
    if (cspNonce) {
      styleEl.setAttribute('nonce', cspNonce);
    }
  }

  const walker = doc.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
  let current: Node | null = root;
  while (current) {
    if (current instanceof Element) {
      for (const attr of Array.from(current.attributes)) {
        const name = attr.name.toLowerCase();
        if (
          name.startsWith('on') ||
          ((name === 'href' || name === 'xlink:href') &&
            attr.value.trim().toLowerCase().startsWith('javascript:'))
        ) {
          current.removeAttribute(attr.name);
        }
      }
    }
    current = walker.nextNode();
  }

  const imported = document.importNode(root, true) as unknown as SVGSVGElement;
  if (cspNonce) {
    for (const styleEl of Array.from(imported.querySelectorAll('style'))) {
      styleEl.setAttribute('nonce', cspNonce);
      if ('nonce' in styleEl) {
        (styleEl as unknown as { nonce: string }).nonce = cspNonce;
      }
    }
  }
  return imported;
}

/**
 * Smooth pan/zoom controller for SVG canvases:
 * - Caches intrinsic `viewBox` dimensions (`data-vb-w` / `data-vb-h`) before
 *   mutating CSS width/height so repeated zooms never drift.
 * - Anchors `Ctrl/Cmd+Wheel` zoom to cursor coordinates `(anchorX, anchorY)`.
 * - Implements drag-to-pan with a 4px movement threshold and capture-phase
 *   click suppression after a drag so panning never triggers navigation clicks.
 */
export class SvgCanvasController {
  private scale = 1;
  private baseWidth = 0;
  private baseHeight = 0;
  private svg: SVGSVGElement | null = null;

  private isPointerDown = false;
  private isDragging = false;
  private suppressNextClick = false;
  private startX = 0;
  private startY = 0;
  private startScrollLeft = 0;
  private startScrollTop = 0;

  constructor(
    private readonly viewport: HTMLElement,
    private readonly onZoomChange?: (scale: number) => void,
  ) {
    this.attachEvents();
  }

  get currentScale(): number {
    return this.scale;
  }

  setSvg(svg: SVGSVGElement | null, options: { fit?: boolean } = {}): void {
    this.viewport.replaceChildren();
    this.svg = svg;
    if (!svg) {
      this.baseWidth = 0;
      this.baseHeight = 0;
      return;
    }

    const { width, height } = readIntrinsicDimensions(svg);
    this.baseWidth = width;
    this.baseHeight = height;
    svg.setAttribute('data-vb-w', String(width));
    svg.setAttribute('data-vb-h', String(height));
    this.viewport.appendChild(svg);

    if (options.fit) {
      this.fit();
    } else {
      this.applyScale(this.scale);
    }
  }

  fit(): void {
    if (!this.svg || this.baseWidth <= 0 || this.baseHeight <= 0) return;
    const availW = Math.max(120, this.viewport.clientWidth - 32);
    const availH = Math.max(120, this.viewport.clientHeight - 32);
    const fitScale = clampScale(
      Math.min(1, availW / this.baseWidth, availH / this.baseHeight),
    );
    this.applyScale(fitScale);
    this.viewport.scrollLeft = 0;
    this.viewport.scrollTop = 0;
  }

  reset100(): void {
    this.applyScale(1);
  }

  zoomBy(factor: number): void {
    const anchorX = this.viewport.clientWidth / 2;
    const anchorY = this.viewport.clientHeight / 2;
    this.zoomAt(this.scale * factor, anchorX, anchorY);
  }

  private zoomAt(targetScale: number, anchorX: number, anchorY: number): void {
    const next = computeAnchoredZoom({
      oldScale: this.scale,
      targetScale,
      scrollLeft: this.viewport.scrollLeft,
      scrollTop: this.viewport.scrollTop,
      anchorX,
      anchorY,
    });
    this.applyScale(next.scale);
    this.viewport.scrollLeft = next.scrollLeft;
    this.viewport.scrollTop = next.scrollTop;
  }

  private applyScale(nextScale: number): void {
    this.scale = clampScale(nextScale);
    if (this.svg && this.baseWidth > 0 && this.baseHeight > 0) {
      this.svg.style.width = `${Math.round(this.baseWidth * this.scale)}px`;
      this.svg.style.height = `${Math.round(this.baseHeight * this.scale)}px`;
    }
    this.onZoomChange?.(this.scale);
  }

  private attachEvents(): void {
    this.viewport.addEventListener(
      'wheel',
      (e) => {
        if (!this.svg || !(e.ctrlKey || e.metaKey)) return;
        e.preventDefault();
        const rect = this.viewport.getBoundingClientRect();
        const anchorX = e.clientX - rect.left;
        const anchorY = e.clientY - rect.top;
        const factor = e.deltaY < 0 ? 1.15 : 1 / 1.15;
        this.zoomAt(this.scale * factor, anchorX, anchorY);
      },
      { passive: false },
    );

    this.viewport.addEventListener('pointerdown', (e) => {
      if (e.button !== 0 || !this.svg) return;
      this.isPointerDown = true;
      this.isDragging = false;
      this.startX = e.clientX;
      this.startY = e.clientY;
      this.startScrollLeft = this.viewport.scrollLeft;
      this.startScrollTop = this.viewport.scrollTop;
    });

    window.addEventListener('pointermove', (e) => {
      if (!this.isPointerDown) return;
      const dx = e.clientX - this.startX;
      const dy = e.clientY - this.startY;
      if (!this.isDragging && shouldStartDrag(dx, dy)) {
        this.isDragging = true;
        this.viewport.classList.add('pp-dragging');
      }
      if (this.isDragging) {
        this.viewport.scrollLeft = this.startScrollLeft - dx;
        this.viewport.scrollTop = this.startScrollTop - dy;
      }
    });

    const endDrag = (): void => {
      if (!this.isPointerDown) return;
      if (this.isDragging) {
        this.suppressNextClick = true;
        setTimeout(() => {
          this.suppressNextClick = false;
        }, 0);
      }
      this.isPointerDown = false;
      this.isDragging = false;
      this.viewport.classList.remove('pp-dragging');
    };

    window.addEventListener('pointerup', endDrag);
    window.addEventListener('pointercancel', endDrag);

    // Capture-phase click suppression so drag-to-pan never activates SVG links.
    this.viewport.addEventListener(
      'click',
      (e) => {
        if (this.suppressNextClick) {
          this.suppressNextClick = false;
          e.preventDefault();
          e.stopPropagation();
        }
      },
      true,
    );
  }
}

function readIntrinsicDimensions(svg: SVGSVGElement): {
  width: number;
  height: number;
} {
  const attrW = Number.parseFloat(svg.getAttribute('data-vb-w') ?? '');
  const attrH = Number.parseFloat(svg.getAttribute('data-vb-h') ?? '');
  if (Number.isFinite(attrW) && attrW > 0 && Number.isFinite(attrH) && attrH > 0) {
    return { width: attrW, height: attrH };
  }

  const vb = svg.getAttribute('viewBox');
  if (vb) {
    const parts = vb
      .trim()
      .split(/[\s,]+/)
      .map(Number);
    if (parts.length === 4 && parts[2] > 0 && parts[3] > 0) {
      return { width: parts[2], height: parts[3] };
    }
  }

  const rawW = Number.parseFloat(svg.getAttribute('width') ?? '');
  const rawH = Number.parseFloat(svg.getAttribute('height') ?? '');
  return {
    width: Number.isFinite(rawW) && rawW > 0 ? rawW : 600,
    height: Number.isFinite(rawH) && rawH > 0 ? rawH : 300,
  };
}
