import { SurfaceTheme, SurfaceHitNode, SurfaceHitTree, SurfaceDrawList } from "../modules/Workspace.psm1";

export enum AppearanceCommand {
    None = 0,
    SelectScheme0 = 10,
    SelectScheme1 = 11,
    SelectScheme2 = 12,
    SelectScheme3 = 13,
    SelectScheme4 = 14,
    SelectScheme5 = 15,
    ToggleHighContrast = 20,
    DecreaseFontScale = 30,
    IncreaseFontScale = 31,
    ResetDefaults = 40
}

export class TerminalAppearanceView {
    Theme: SurfaceTheme;
    HitTree: SurfaceHitTree;
    DrawList: SurfaceDrawList;
    AccentColors: Int32Array;
    SelectedSchemeIndex: i32 = 0;
    HighContrast: boolean = false;
    FontScalePercent: i32 = 100;
    ScrollOffset: f32 = 0.0;
    MaxScroll: f32 = 0.0;
    CommandCount: i32 = 0;
    CulledSectionCount: i32 = 0;

    constructor() {
        this.Theme = new SurfaceTheme();
        this.HitTree = new SurfaceHitTree();
        this.DrawList = new SurfaceDrawList();
        this.AccentColors = new Int32Array(6);
        this.AccentColors[0] = 0xff60cdff;
        this.AccentColors[1] = 0xff7bd88f;
        this.AccentColors[2] = 0xfff9f1a5;
        this.AccentColors[3] = 0xffff9e64;
        this.AccentColors[4] = 0xfff7768e;
        this.AccentColors[5] = 0xffbb9af7;
        this.SyncPalette();
    }

    SyncPalette(): void {
        let accent: i32 = this.AccentColors[this.SelectedSchemeIndex];
        this.Theme.Accent = accent;
        if (this.HighContrast) {
            this.Theme.PageBg = 0xff111111;
            this.Theme.CardBg = 0xff1e1e1e;
            this.Theme.ControlBg = 0xff323232;
            this.Theme.TextPrimary = 0xffffffff;
            this.Theme.TextHint = 0xffdcdce4;
        } else {
            this.Theme.PageBg = 0xff202020;
            this.Theme.CardBg = 0xff303030;
            this.Theme.ControlBg = 0xff424242;
            this.Theme.TextPrimary = 0xfff5f5f5;
            this.Theme.TextHint = 0xffbbbbbf;
        }
    }

    MeasureAndArrange(left: f32, top: f32, width: f32, height: f32, unit: f32, typeface: IntPtr): void {
        this.HitTree.BeginFrame();
        this.DrawList.ClearCommands();
        this.CulledSectionCount = 0;

        let compact: boolean = width < f32(11.0) * unit;
        let pad: f32 = f32(0.32) * unit;
        let radius: f32 = f32(0.18) * unit;
        let clipTop: f32 = top + f32(0.9) * unit;
        let clipBottom: f32 = top + height - pad;
        let contentWidth: f32 = width - f32(2.0) * pad;
        let right: f32 = left + width;

        // Background fill and pinned header strip
        this.DrawList.Rect(left, top, right, top + height, this.Theme.PageBg);
        this.DrawList.Rect(left, top, right, clipTop, this.Theme.NavBg);
        this.DrawList.Text("Appearance", left + pad, top + f32(0.58) * unit, f32(0.34) * unit, this.Theme.TextPrimary, typeface);

        let cursorY: f32 = clipTop + pad - this.ScrollOffset;
        let sectionGap: f32 = f32(0.24) * unit;

        // Section 1: Color Scheme / Accent Grid
        let schemeHeight: f32 = compact ? f32(2.4) * unit : f32(1.7) * unit;
        if ((cursorY + schemeHeight) > clipTop && cursorY < clipBottom) {
            this.DrawList.RoundRect(left + pad, cursorY, right - pad, cursorY + schemeHeight, radius, this.Theme.CardBg);
            this.DrawList.Text("Color scheme accent", left + pad * f32(1.6), cursorY + f32(0.45) * unit, f32(0.25) * unit, this.Theme.TextPrimary, typeface);
            let cols: i32 = compact ? 3 : 6;
            let cellW: f32 = (contentWidth - pad * f32(1.2)) / f32(cols);
            let chipSize: f32 = f32(0.56) * unit;
            for (let idx: i32 = 0; idx < 6; idx++) {
                let row: i32 = i32(Math.trunc(idx / cols));
                let col: i32 = idx % cols;
                let sx: f32 = left + pad * f32(1.6) + f32(col) * cellW;
                let sy: f32 = cursorY + f32(0.68) * unit + f32(row) * f32(0.76) * unit;
                let color: i32 = this.AccentColors[idx];
                if (idx == this.SelectedSchemeIndex) {
                    this.DrawList.RoundRect(sx - f32(0.06) * unit, sy - f32(0.06) * unit, sx + chipSize + f32(0.06) * unit, sy + chipSize + f32(0.06) * unit, radius * f32(0.6), this.Theme.TextPrimary);
                }
                this.DrawList.RoundRect(sx, sy, sx + chipSize, sy + chipSize, radius * f32(0.5), color);
                let cmd: i32 = 10 + idx;
                this.HitTree.AddClipped("scheme-" + idx, sx, sy, sx + chipSize, sy + chipSize, cmd, "scheme", f64(clipTop), f64(clipBottom));
            }
        } else {
            this.CulledSectionCount++;
        }
        cursorY += schemeHeight + sectionGap;

        // Section 2: High Contrast Switch
        let contrastHeight: f32 = f32(1.1) * unit;
        if ((cursorY + contrastHeight) > clipTop && cursorY < clipBottom) {
            this.DrawList.RoundRect(left + pad, cursorY, right - pad, cursorY + contrastHeight, radius, this.Theme.CardBg);
            this.DrawList.Text("High contrast mode", left + pad * f32(1.6), cursorY + f32(0.64) * unit, f32(0.24) * unit, this.Theme.TextPrimary, typeface);
            let trackW: f32 = f32(1.0) * unit;
            let trackH: f32 = f32(0.48) * unit;
            let trackX: f32 = right - pad * f32(1.6) - trackW;
            let trackY: f32 = cursorY + (contrastHeight - trackH) * f32(0.5);
            let trackColor: i32 = this.HighContrast ? this.Theme.Accent : this.Theme.InactiveTrack;
            this.DrawList.RoundRect(trackX, trackY, trackX + trackW, trackY + trackH, trackH * f32(0.5), trackColor);
            let thumbR: f32 = trackH * f32(0.36);
            let thumbX: f32 = this.HighContrast ? (trackX + trackW - trackH * f32(0.5)) : (trackX + trackH * f32(0.5));
            this.DrawList.Circle(thumbX, trackY + trackH * f32(0.5), thumbR, this.Theme.TextPrimary);
            this.HitTree.AddClipped("high-contrast", left + pad, cursorY, right - pad, cursorY + contrastHeight, 20, "contrast", f64(clipTop), f64(clipBottom));
        } else {
            this.CulledSectionCount++;
        }
        cursorY += contrastHeight + sectionGap;

        // Section 3: Font Scale Stepper
        let scaleHeight: f32 = f32(1.1) * unit;
        if ((cursorY + scaleHeight) > clipTop && cursorY < clipBottom) {
            this.DrawList.RoundRect(left + pad, cursorY, right - pad, cursorY + scaleHeight, radius, this.Theme.CardBg);
            this.DrawList.Text("Font size " + this.FontScalePercent + "%", left + pad * f32(1.6), cursorY + f32(0.64) * unit, f32(0.24) * unit, this.Theme.TextPrimary, typeface);
            let btnW: f32 = f32(0.72) * unit;
            let btnH: f32 = f32(0.58) * unit;
            let btnY: f32 = cursorY + (scaleHeight - btnH) * f32(0.5);
            let plusX: f32 = right - pad * f32(1.6) - btnW;
            let minusX: f32 = plusX - btnW - f32(0.16) * unit;
            this.DrawList.RoundRect(minusX, btnY, minusX + btnW, btnY + btnH, radius * f32(0.5), this.Theme.ControlBg);
            this.DrawList.Text("-", minusX + btnW * f32(0.38), btnY + btnH * f32(0.68), f32(0.28) * unit, this.Theme.TextPrimary, typeface);
            this.DrawList.RoundRect(plusX, btnY, plusX + btnW, btnY + btnH, radius * f32(0.5), this.Theme.ControlBg);
            this.DrawList.Text("+", plusX + btnW * f32(0.34), btnY + btnH * f32(0.68), f32(0.28) * unit, this.Theme.TextPrimary, typeface);
            this.HitTree.AddClipped("scale-down", minusX, btnY, minusX + btnW, btnY + btnH, 30, "scale-", f64(clipTop), f64(clipBottom));
            this.HitTree.AddClipped("scale-up", plusX, btnY, plusX + btnW, btnY + btnH, 31, "scale+", f64(clipTop), f64(clipBottom));
        } else {
            this.CulledSectionCount++;
        }
        cursorY += scaleHeight + sectionGap;

        // Section 4: Buffer Preview + Reset Action
        let previewHeight: f32 = f32(1.3) * unit;
        if ((cursorY + previewHeight) > clipTop && cursorY < clipBottom) {
            this.DrawList.RoundRect(left + pad, cursorY, right - pad, cursorY + previewHeight, radius, this.Theme.PreviewBg);
            this.DrawList.Text("function Render() { return Accent; }", left + pad * f32(1.6), cursorY + f32(0.58) * unit, f32(0.22) * unit, this.Theme.Accent, typeface);
            let resetW: f32 = f32(1.4) * unit;
            let resetH: f32 = f32(0.46) * unit;
            let resetX: f32 = left + pad * f32(1.6);
            let resetY: f32 = cursorY + previewHeight - resetH - f32(0.18) * unit;
            this.DrawList.RoundRect(resetX, resetY, resetX + resetW, resetY + resetH, radius * f32(0.5), this.Theme.ControlBg);
            this.DrawList.Text("Reset", resetX + f32(0.3) * unit, resetY + resetH * f32(0.68), f32(0.22) * unit, this.Theme.TextHint, typeface);
            this.HitTree.AddClipped("reset", resetX, resetY, resetX + resetW, resetY + resetH, 40, "reset", f64(clipTop), f64(clipBottom));
        } else {
            this.CulledSectionCount++;
        }
        cursorY += previewHeight + pad;

        let contentHeight: f32 = (cursorY + this.ScrollOffset) - clipTop;
        let viewportHeight: f32 = clipBottom - clipTop;
        this.MaxScroll = contentHeight > viewportHeight ? (contentHeight - viewportHeight) : f32(0.0);
        this.CommandCount = this.DrawList.Count;
    }

    ScrollBy(deltaY: f32): void {
        let next: f32 = this.ScrollOffset + deltaY;
        if (next < f32(0.0)) { next = f32(0.0); }
        if (next > this.MaxScroll) { next = this.MaxScroll; }
        this.ScrollOffset = next;
    }

    HandlePointerDown(x: f32, y: f32): boolean {
        let cmd: i32 = this.HitTree.Hit(x, y);
        if (cmd < 0) { return false; }
        if (cmd >= 10 && cmd <= 15) {
            this.SelectedSchemeIndex = cmd - 10;
            this.SyncPalette();
            return true;
        }
        switch (cmd) {
            case 20:
                this.HighContrast = !this.HighContrast;
                this.SyncPalette();
                return true;
            case 30:
                if (this.FontScalePercent > 60) { this.FontScalePercent -= 10; }
                return true;
            case 31:
                if (this.FontScalePercent < 200) { this.FontScalePercent += 10; }
                return true;
            case 40:
                this.SelectedSchemeIndex = 0;
                this.HighContrast = false;
                this.FontScalePercent = 100;
                this.ScrollOffset = f32(0.0);
                this.SyncPalette();
                return true;
        }
        return false;
    }
}
