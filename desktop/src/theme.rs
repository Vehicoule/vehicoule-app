//! Lean Neutral Expressive token layer (`docs/DESIGN.md` §1–2).

use gpui_kit::component::{Theme, ThemeMode as KitThemeMode};
use gpui_kit::{
    App, Global, Hsla, Pixels, SharedString, WindowAppearance, WindowBackgroundAppearance, px, rgb,
};
use vehicoule_core::AccentSeed;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ThemeMode {
    #[default]
    System,
    Light,
    Dark,
    BlackOled,
}

impl ThemeMode {
    pub fn resolve(self, system: WindowAppearance) -> Self {
        match self {
            Self::System => match system {
                WindowAppearance::Light | WindowAppearance::VibrantLight => Self::Light,
                WindowAppearance::Dark | WindowAppearance::VibrantDark => Self::Dark,
            },
            concrete => concrete,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ContrastMode {
    #[default]
    Standard,
    High,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SurfaceToken {
    pub bg: Hsla,
    pub border: Hsla,
    pub blur_radius: Pixels,
}

/// Neutral Expressive desktop tokens plus 4 surgical dynamic OkLab accent fields.
#[derive(Debug, Clone, PartialEq)]
pub struct ThemeTokens {
    pub preference: ThemeMode,
    pub mode: ThemeMode,
    pub contrast: ContrastMode,
    pub font_family: SharedString,
    pub accent_seed: AccentSeed,
    pub backdrop: Hsla,
    pub chrome: SurfaceToken,
    pub floating: SurfaceToken,
    pub scrim: SurfaceToken,
    pub text_primary: Hsla,
    pub text_secondary: Hsla,
    pub icon_primary: Hsla,
    pub icon_muted: Hsla,
    pub accent_halo: Hsla,
    pub accent_play: Hsla,
    pub accent_progress: Hsla,
    pub accent_indicator: Hsla,
}

impl Global for ThemeTokens {}

struct NeutralPalette {
    backdrop: u32,
    floating: u32,
    text_primary: u32,
    text_secondary: u32,
    icon_primary: u32,
    icon_muted: u32,
    border: (u32, f32),
}

impl ThemeTokens {
    pub fn new(
        preference: ThemeMode,
        system: WindowAppearance,
        contrast: ContrastMode,
        font_family: SharedString,
        accent_seed: AccentSeed,
    ) -> Self {
        let mode = preference.resolve(system);
        let (high, light) = (contrast == ContrastMode::High, mode == ThemeMode::Light);
        let opaque = mode == ThemeMode::BlackOled || high;
        let p = neutral_palette(mode, high);
        let (chrome_a, float_a, blur_ch, blur_fl) = match (opaque, light) {
            (true, _) => (1.0, 1.0, 0.0, 0.0),
            (false, true) => (0.60, 0.86, 20.0, 16.0),
            (false, false) => (0.54, 0.82, 24.0, 16.0),
        };
        let border = color(p.border.0, p.border.1);
        let chrome_hex = if light && high { 0xF5F6F8 } else { p.backdrop };
        let (accent_halo, accent_play, accent_progress, accent_indicator) =
            surgical_accents(accent_seed, mode, contrast);
        Self {
            preference,
            mode,
            contrast,
            font_family,
            accent_seed,
            backdrop: color(p.backdrop, 1.0),
            chrome: SurfaceToken {
                bg: color(chrome_hex, chrome_a),
                border,
                blur_radius: px(blur_ch),
            },
            floating: SurfaceToken {
                bg: color(p.floating, float_a),
                border,
                blur_radius: px(blur_fl),
            },
            scrim: SurfaceToken {
                bg: color(0x000000, if light { 0.36 } else { 0.62 }),
                border: Hsla::transparent_black(),
                blur_radius: px(0.0),
            },
            text_primary: color(p.text_primary, 1.0),
            text_secondary: color(p.text_secondary, 1.0),
            icon_primary: color(p.icon_primary, 1.0),
            icon_muted: color(p.icon_muted, 1.0),
            accent_halo,
            accent_play,
            accent_progress,
            accent_indicator,
        }
    }

    /// Updates ONLY the 4 surgical accent fields (never touches `gpui_kit::component::Theme`).
    pub fn set_accent(&mut self, seed: AccentSeed) {
        self.accent_seed = seed;
        let (h, p, pr, i) = surgical_accents(seed, self.mode, self.contrast);
        (
            self.accent_halo,
            self.accent_play,
            self.accent_progress,
            self.accent_indicator,
        ) = (h, p, pr, i);
    }

    /// Re-resolves [`ThemeMode::System`] on OS appearance changes while preserving contrast and accent.
    pub fn sync_appearance(appearance: WindowAppearance, cx: &mut App) -> bool {
        let cur = cx.global::<Self>().clone();
        let next_mode = cur.preference.resolve(appearance);
        if next_mode == cur.mode {
            return false;
        }
        Self::new(
            cur.preference,
            appearance,
            cur.contrast,
            cur.font_family,
            cur.accent_seed,
        )
        .apply_neutral_theme(cx);
        true
    }

    pub fn window_background_appearance(&self) -> WindowBackgroundAppearance {
        if self.mode == ThemeMode::BlackOled || self.contrast == ContrastMode::High {
            WindowBackgroundAppearance::Opaque
        } else {
            WindowBackgroundAppearance::Blurred
        }
    }

    /// Syncs the strictly neutral `gpui-kit` Theme (never injects dynamic OkLab accent).
    pub fn apply_neutral_theme(&self, cx: &mut App) {
        let kit = if self.mode == ThemeMode::Light {
            KitThemeMode::Light
        } else {
            KitThemeMode::Dark
        };
        Theme::change(kit, None, cx);
        Theme::update(cx, |t| {
            t.font_family = self.font_family.clone();
            t.colors.background = self.backdrop;
            t.colors.foreground = self.text_primary;
            t.colors.muted_foreground = self.text_secondary;
            t.colors.border = self.floating.border;
            t.colors.primary = self.text_primary;
            t.colors.primary_foreground = self.backdrop;
        });
        cx.set_global(self.clone());
    }
}

fn neutral_palette(mode: ThemeMode, high: bool) -> NeutralPalette {
    let mk =
        |backdrop, floating, text_primary, text_secondary, icon_primary, icon_muted, border| {
            NeutralPalette {
                backdrop,
                floating,
                text_primary,
                text_secondary,
                icon_primary,
                icon_muted,
                border,
            }
        };
    match (mode, high) {
        (ThemeMode::Light, false) => mk(
            0xF2F3F5,
            0xFFFFFF,
            0x121316,
            0x545760,
            0x1E2026,
            0x5F636E,
            (0x121316, 0.10),
        ),
        (ThemeMode::Light, true) => mk(
            0xFFFFFF,
            0xFFFFFF,
            0x000000,
            0x33363D,
            0x000000,
            0x3D4048,
            (0x3A3D45, 1.0),
        ),
        (ThemeMode::BlackOled, false) => mk(
            0x000000,
            0x0B0C0E,
            0xF5F6F8,
            0xA8ACB6,
            0xEBECEF,
            0x969AA5,
            (0xFFFFFF, 0.12),
        ),
        (ThemeMode::BlackOled, true) => mk(
            0x000000,
            0x000000,
            0xFFFFFF,
            0xDCDFE6,
            0xFFFFFF,
            0xCFD3DC,
            (0xA0A4B0, 1.0),
        ),
        (_, false) => mk(
            0x101114,
            0x18191D,
            0xF3F4F6,
            0xA6AAB4,
            0xE8EAEE,
            0x9498A3,
            (0xFFFFFF, 0.09),
        ),
        (_, true) => mk(
            0x0A0B0D,
            0x121317,
            0xFFFFFF,
            0xD4D7DF,
            0xFFFFFF,
            0xC4C8D2,
            (0x8E939F, 1.0),
        ),
    }
}

fn color(hex: u32, alpha: f32) -> Hsla {
    Hsla::from(rgb(hex)).alpha(alpha)
}

fn surgical_accents(
    seed: AccentSeed,
    mode: ThemeMode,
    ct: ContrastMode,
) -> (Hsla, Hsla, Hsla, Hsla) {
    let [r, g, b] = seed.rgb;
    let base = color(
        (u32::from(r) << 16) | (u32::from(g) << 8) | u32::from(b),
        1.0,
    );
    let halo = match (mode, ct) {
        (_, ContrastMode::High) => 0.0,
        (ThemeMode::Light, _) => 0.12,
        _ => 0.16,
    };
    let ind = if ct == ContrastMode::High { 1.0 } else { 0.90 };
    (base.alpha(halo), base, base, base.alpha(ind))
}

#[cfg(test)]
mod tests {
    use gpui_kit::Rgba;
    use vehicoule_core::BRAND_ACCENT_SEED_RGB;

    use super::*;

    fn over(fg: Hsla, bg: Hsla) -> Rgba {
        let (f, b) = (Rgba::from(fg), Rgba::from(bg));
        let a = f.a.clamp(0.0, 1.0);
        Rgba {
            r: f.r * a + b.r * (1.0 - a),
            g: f.g * a + b.g * (1.0 - a),
            b: f.b * a + b.b * (1.0 - a),
            a: 1.0,
        }
    }

    fn ratio(fg: Hsla, bg: Hsla) -> f32 {
        let lin = |v: f32| {
            if v <= 0.04045 {
                v / 12.92
            } else {
                ((v + 0.055) / 1.055).powf(2.4)
            }
        };
        let lum = |x: Rgba| 0.2126 * lin(x.r) + 0.7152 * lin(x.g) + 0.0722 * lin(x.b);
        let (l1, l2) = (lum(over(fg, bg)), lum(bg.into()));
        (l1.max(l2) + 0.05) / (l1.min(l2) + 0.05)
    }

    #[test]
    fn wcag_aa_system_resolution_and_brand_fallback_hold() {
        assert_eq!(
            ThemeMode::System.resolve(WindowAppearance::Light),
            ThemeMode::Light
        );
        assert_eq!(
            ThemeMode::System.resolve(WindowAppearance::Dark),
            ThemeMode::Dark
        );
        assert_eq!(
            ThemeMode::BlackOled.resolve(WindowAppearance::Light),
            ThemeMode::BlackOled
        );
        assert_eq!(BRAND_ACCENT_SEED_RGB, [0x5B, 0x7C, 0xFA]);
        for mode in [ThemeMode::Light, ThemeMode::Dark, ThemeMode::BlackOled] {
            for ct in [ContrastMode::Standard, ContrastMode::High] {
                let t = ThemeTokens::new(
                    mode,
                    WindowAppearance::Dark,
                    ct,
                    "Google Sans Flex".into(),
                    AccentSeed::brand_fallback(),
                );
                for s in [
                    over(t.floating.bg, t.backdrop).into(),
                    over(t.chrome.bg, t.backdrop).into(),
                    t.backdrop,
                ] {
                    assert!(ratio(t.text_primary, s) >= 4.5 && ratio(t.text_secondary, s) >= 4.5);
                    assert!(ratio(t.icon_primary, s) >= 3.0 && ratio(t.icon_muted, s) >= 3.0);
                }
                let opaque = mode == ThemeMode::BlackOled || ct == ContrastMode::High;
                assert_eq!(
                    t.window_background_appearance() == WindowBackgroundAppearance::Opaque,
                    opaque
                );
                assert!(!opaque || t.floating.bg.a == 1.0);
            }
        }
        let t = ThemeTokens::new(
            ThemeMode::Dark,
            WindowAppearance::Dark,
            ContrastMode::Standard,
            "Google Sans Flex".into(),
            AccentSeed::brand_fallback(),
        );
        let p = Rgba::from(t.accent_play);
        let actual = [
            (p.r * 255.0).round() as u8,
            (p.g * 255.0).round() as u8,
            (p.b * 255.0).round() as u8,
        ];
        assert_eq!(actual, BRAND_ACCENT_SEED_RGB);
        assert_eq!(t.accent_progress, t.accent_play);
        assert!(t.accent_halo.a > 0.0 && t.accent_halo.a <= 0.2 && t.accent_indicator.a >= 0.85);
    }
}
