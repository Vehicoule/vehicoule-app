//! Pure-Rust OkLab dynamic artwork accent extractor (`docs/DESIGN.md` §1).
//!
//! Downscales artwork to a tiny 32x32 thumbnail with strict image decode limits
//! (decompression-bomb protection), clusters salient chromatic pixels in OkLab/OkLCh hue
//! buckets, clamps lightness/chroma into a Neutral Expressive accent range, and falls back
//! to [`crate::model::BRAND_ACCENT_SEED_RGB`] when artwork is low-chroma or undecodable.

use std::io::Cursor;

use image::imageops::FilterType;
use image::{ImageReader, Limits};

use crate::error::CoreError;
use crate::model::AccentSeed;

const THUMB_SIZE: u32 = 32;
const HUE_BINS: usize = 36;
const MIN_CHROMA_FOR_ACCENT: f32 = 0.045;
const MIN_CHROMATIC_PIXEL_RATIO: f32 = 0.02;
const TARGET_LIGHTNESS_MIN: f32 = 0.58;
const TARGET_LIGHTNESS_MAX: f32 = 0.72;
const TARGET_CHROMA_MIN: f32 = 0.10;
const TARGET_CHROMA_MAX: f32 = 0.19;
const MAX_DECODE_ALLOC_BYTES: u64 = 16 * 1024 * 1024;
const MAX_IMAGE_DIM: u32 = 8192;

/// Decodes image bytes under strict memory/dimension limits and extracts an [`AccentSeed`].
/// Returns `Err(CoreError::InvalidInput)` if the payload is not a valid supported image.
pub fn decode_and_extract_accent(image_bytes: &[u8]) -> Result<AccentSeed, CoreError> {
    let mut reader = ImageReader::new(Cursor::new(image_bytes))
        .with_guessed_format()
        .map_err(|e| CoreError::InvalidInput(format!("artwork format probe failed: {e}")))?;

    let mut limits = Limits::default();
    limits.max_alloc = Some(MAX_DECODE_ALLOC_BYTES);
    limits.max_image_width = Some(MAX_IMAGE_DIM);
    limits.max_image_height = Some(MAX_IMAGE_DIM);
    reader.limits(limits);

    let img = reader
        .decode()
        .map_err(|e| CoreError::InvalidInput(format!("artwork decode failed: {e}")))?;
    let thumb = img
        .resize_exact(THUMB_SIZE, THUMB_SIZE, FilterType::Triangle)
        .to_rgba8();

    let mut bins = [(0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32); HUE_BINS]; // (weight, sum_l, sum_a, sum_b)
    let mut opaque_pixels = 0u32;
    let mut chromatic_pixels = 0u32;

    for px in thumb.pixels() {
        let [r, g, b, a] = px.0;
        if a < 128 {
            continue;
        }
        opaque_pixels += 1;
        let (l, ok_a, ok_b) = srgb_to_oklab(r, g, b);
        let chroma = (ok_a * ok_a + ok_b * ok_b).sqrt();
        if chroma < MIN_CHROMA_FOR_ACCENT || !(0.12..=0.94).contains(&l) {
            continue;
        }
        chromatic_pixels += 1;
        let lightness_salience = 1.0 - ((l - 0.58).abs() * 1.1).min(0.8);
        let weight = chroma * chroma * lightness_salience;

        let hue = ok_b.atan2(ok_a); // [-pi, pi]
        let norm_hue = (hue + std::f32::consts::PI) / (2.0 * std::f32::consts::PI);
        let bin_idx = ((norm_hue * HUE_BINS as f32) as usize).min(HUE_BINS - 1);
        bins[bin_idx].0 += weight;
        bins[bin_idx].1 += l * weight;
        bins[bin_idx].2 += ok_a * weight;
        bins[bin_idx].3 += ok_b * weight;
    }

    if opaque_pixels == 0
        || (chromatic_pixels as f32 / opaque_pixels as f32) < MIN_CHROMATIC_PIXEL_RATIO
    {
        return Ok(AccentSeed::brand_fallback());
    }

    let best = bins
        .iter()
        .copied()
        .max_by(|x, y| x.0.total_cmp(&y.0))
        .unwrap_or((0.0, 0.0, 0.0, 0.0));

    if best.0 <= 1e-6 {
        return Ok(AccentSeed::brand_fallback());
    }

    let avg_l = best.1 / best.0;
    let avg_a = best.2 / best.0;
    let avg_b = best.3 / best.0;
    let avg_c = (avg_a * avg_a + avg_b * avg_b).sqrt();
    if avg_c < MIN_CHROMA_FOR_ACCENT {
        return Ok(AccentSeed::brand_fallback());
    }

    let hue = avg_b.atan2(avg_a);
    let clamped_l = avg_l.clamp(TARGET_LIGHTNESS_MIN, TARGET_LIGHTNESS_MAX);
    let clamped_c = avg_c.clamp(TARGET_CHROMA_MIN, TARGET_CHROMA_MAX);
    let rgb = oklab_to_srgb(clamped_l, clamped_c * hue.cos(), clamped_c * hue.sin());

    Ok(AccentSeed {
        rgb,
        is_fallback: false,
    })
}

/// Extracts a Neutral Expressive [`AccentSeed`] from encoded image bytes (JPEG/PNG/WebP),
/// returning [`AccentSeed::brand_fallback`] on decode error or low-chroma artwork.
pub fn extract_accent_from_bytes(image_bytes: &[u8]) -> AccentSeed {
    decode_and_extract_accent(image_bytes).unwrap_or_else(|_| AccentSeed::brand_fallback())
}

fn srgb_u8_to_linear(v: u8) -> f32 {
    let x = f32::from(v) / 255.0;
    if x <= 0.04045 {
        x / 12.92
    } else {
        ((x + 0.055) / 1.055).powf(2.4)
    }
}

fn linear_to_srgb_u8(v: f32) -> u8 {
    let clamped = v.clamp(0.0, 1.0);
    let s = if clamped <= 0.003_130_8 {
        12.92 * clamped
    } else {
        1.055 * clamped.powf(1.0 / 2.4) - 0.055
    };
    (s * 255.0).round().clamp(0.0, 255.0) as u8
}

/// Converts sRGB `[0..255]` to Bjorn Ottosson's OkLab `(L, a, b)`.
fn srgb_to_oklab(r: u8, g: u8, b: u8) -> (f32, f32, f32) {
    let lr = srgb_u8_to_linear(r);
    let lg = srgb_u8_to_linear(g);
    let lb = srgb_u8_to_linear(b);

    let l = 0.412_221_46 * lr + 0.536_332_55 * lg + 0.051_445_995 * lb;
    let m = 0.211_903_5 * lr + 0.680_699_5 * lg + 0.107_396_96 * lb;
    let s = 0.088_302_46 * lr + 0.281_718_85 * lg + 0.629_978_7 * lb;

    let l_ = l.cbrt();
    let m_ = m.cbrt();
    let s_ = s.cbrt();

    let ok_l = 0.210_454_26 * l_ + 0.793_617_8 * m_ - 0.004_072_047 * s_;
    let ok_a = 1.977_998_5 * l_ - 2.428_592_2 * m_ + 0.450_593_7 * s_;
    let ok_b = 0.025_904_037 * l_ + 0.782_771_77 * m_ - 0.808_675_77 * s_;
    (ok_l, ok_a, ok_b)
}

/// Converts OkLab `(L, a, b)` back to clamped sRGB `[0..255]`.
fn oklab_to_srgb(ok_l: f32, ok_a: f32, ok_b: f32) -> [u8; 3] {
    let l_ = ok_l + 0.396_337_78 * ok_a + 0.215_803_76 * ok_b;
    let m_ = ok_l - 0.105_561_346 * ok_a - 0.063_854_17 * ok_b;
    let s_ = ok_l - 0.089_484_18 * ok_a - 1.291_485_5 * ok_b;

    let l = l_ * l_ * l_;
    let m = m_ * m_ * m_;
    let s = s_ * s_ * s_;

    let lr = 4.076_741_7 * l - 3.307_711_6 * m + 0.230_969_94 * s;
    let lg = -1.268_438 * l + 2.609_757_4 * m - 0.341_319_38 * s;
    let lb = -0.004_196_086_3 * l - 0.703_418_6 * m + 1.707_614_7 * s;

    [
        linear_to_srgb_u8(lr),
        linear_to_srgb_u8(lg),
        linear_to_srgb_u8(lb),
    ]
}

#[cfg(test)]
mod tests {
    use image::{ImageFormat, Rgb, RgbImage};

    use super::*;
    use crate::model::BRAND_ACCENT_SEED_RGB;

    fn solid_png(rgb: [u8; 3]) -> Vec<u8> {
        let img = RgbImage::from_pixel(32, 32, Rgb(rgb));
        let mut buf = Cursor::new(Vec::new());
        img.write_to(&mut buf, ImageFormat::Png).unwrap();
        buf.into_inner()
    }

    #[test]
    fn extracts_chromatic_accent_and_falls_back_on_gray_speck_or_invalid_bytes() {
        let warm_png = solid_png([220, 60, 40]);
        let warm = extract_accent_from_bytes(&warm_png);
        assert!(!warm.is_fallback);
        assert!(
            warm.rgb[0] > warm.rgb[2],
            "expected warm reddish accent: {:?}",
            warm.rgb
        );

        let gray_png = solid_png([128, 128, 128]);
        let gray = extract_accent_from_bytes(&gray_png);
        assert!(gray.is_fallback);
        assert_eq!(gray.rgb, BRAND_ACCENT_SEED_RGB);

        // Grayscale art with a single colored corner pixel must still fall back to brand seed.
        let mut mostly_gray = RgbImage::from_pixel(32, 32, Rgb([120, 120, 120]));
        mostly_gray.put_pixel(0, 0, Rgb([255, 0, 0]));
        let mut speck_buf = Cursor::new(Vec::new());
        mostly_gray
            .write_to(&mut speck_buf, ImageFormat::Png)
            .unwrap();
        let speck = extract_accent_from_bytes(&speck_buf.into_inner());
        assert!(speck.is_fallback);
        assert_eq!(speck.rgb, BRAND_ACCENT_SEED_RGB);

        assert!(decode_and_extract_accent(b"not an image").is_err());
        let broken = extract_accent_from_bytes(b"not an image");
        assert!(broken.is_fallback);
        assert_eq!(broken.rgb, BRAND_ACCENT_SEED_RGB);
    }
}
