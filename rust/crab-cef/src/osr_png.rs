//! Encode one windowless OSR frame as a bounded PNG.
//!
//! A frame is BGRA at the device scale CEF painted it. Screenshot consumers
//! asked for at most `max_pixel_size` on the long edge, and the inline reply
//! path cannot carry an unbounded image, so encoding also holds a hard byte
//! cap. The cap is applied after the long-edge bound: an already small PNG is
//! returned untouched, and a dense image is reduced further until it fits.
//!
//! Nothing here talks to CEF; the conversion and the two bounds are testable
//! from a buffer.

use crate::osr::OsrFrame;
use std::io::Cursor;

/// Largest PNG this module will return.
pub const MAX_PNG_BYTES: usize = 8 * 1024 * 1024;

/// One PNG encoded from an OSR frame.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct OsrPng {
    pub png: Vec<u8>,
    pub width: u32,
    pub height: u32,
}

/// Encode `frame` as PNG, at most `max_pixel_size` on the long edge and at
/// most [`MAX_PNG_BYTES`] long.
///
/// `max_pixel_size` of zero means "no long-edge bound"; the byte cap still
/// applies. Returns `None` only when the frame or the encoded image cannot be
/// represented (a zero dimension, an allocation failure, or a PNG that cannot
/// reach the cap).
pub fn encode(frame: &OsrFrame, max_pixel_size: u32) -> Option<OsrPng> {
    let width = u32::try_from(frame.width).ok()?;
    let height = u32::try_from(frame.height).ok()?;
    let mut rgba = Vec::with_capacity(frame.bgra.len());
    for pixel in frame.bgra.as_chunks::<4>().0 {
        rgba.extend_from_slice(&[pixel[2], pixel[1], pixel[0], pixel[3]]);
    }
    let source = image::RgbaImage::from_raw(width, height, rgba)?;
    let mut image = image::DynamicImage::ImageRgba8(source);
    let longest = width.max(height);
    let mut long_edge = if max_pixel_size == 0 {
        longest
    } else {
        longest.min(max_pixel_size)
    };
    loop {
        let (edge_width, edge_height) = fit_long_edge(image.width(), image.height(), long_edge);
        let rendered = if edge_width == image.width() && edge_height == image.height() {
            image.clone()
        } else {
            image.resize_exact(
                edge_width,
                edge_height,
                image::imageops::FilterType::Triangle,
            )
        };
        let mut png = Vec::new();
        rendered
            .write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png)
            .ok()?;
        if png.len() <= MAX_PNG_BYTES {
            return Some(OsrPng {
                png,
                width: rendered.width(),
                height: rendered.height(),
            });
        }
        let next = cap_long_edge(long_edge, png.len(), MAX_PNG_BYTES)?;
        image = rendered;
        long_edge = next;
    }
}

/// The long-edge bound as concrete image dimensions, never enlarging.
fn fit_long_edge(width: u32, height: u32, max_pixel_size: u32) -> (u32, u32) {
    let longest = width.max(height);
    if max_pixel_size == 0 || longest <= max_pixel_size {
        return (width, height);
    }
    let scale = f64::from(max_pixel_size) / f64::from(longest);
    (
        ((f64::from(width) * scale).round() as u32).max(1),
        ((f64::from(height) * scale).round() as u32).max(1),
    )
}

/// A smaller long edge that should fit `encoded` bytes under `cap`.
///
/// PNG size tracks pixel count, so the linear factor is the square root of the
/// byte ratio. A 5% margin avoids oscillating around the cap because the next
/// encode is not exactly area-proportional. `None` means the image is already
/// one pixel on its long edge (or the length already fits), so no honest
/// downscale remains.
fn cap_long_edge(current: u32, encoded: usize, cap: usize) -> Option<u32> {
    if current <= 1 || encoded <= cap {
        return None;
    }
    let ratio = (cap as f64 / encoded as f64).sqrt() * 0.95;
    let next = (f64::from(current) * ratio).floor() as u32;
    Some(next.clamp(1, current - 1))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(width: i32, height: i32) -> OsrFrame {
        let mut frame = OsrFrame::allocate(width, height).expect("fixture frame");
        for (index, pixel) in frame.bgra.as_chunks_mut::<4>().0.iter_mut().enumerate() {
            let x = (index as u32) % (width as u32);
            let y = (index as u32) / (width as u32);
            pixel.copy_from_slice(&[(x * 5) as u8, (y * 3) as u8, ((x + y) * 2) as u8, 255]);
        }
        frame
    }

    #[test]
    fn long_edge_scales_without_enlarging() {
        assert_eq!(fit_long_edge(4000, 2000, 1200), (1200, 600));
        assert_eq!(fit_long_edge(2000, 4000, 1000), (500, 1000));
        assert_eq!(fit_long_edge(800, 600, 1200), (800, 600));
        assert_eq!(fit_long_edge(800, 600, 0), (800, 600));
        assert_eq!(fit_long_edge(4000, 10, 1), (1, 1));
    }

    #[test]
    fn byte_cap_proposes_a_smaller_edge_and_stops_at_one() {
        let cap = MAX_PNG_BYTES;
        let next = cap_long_edge(1000, cap * 4, cap).expect("a smaller edge");
        assert!(next < 1000, "next edge {next} must shrink");
        assert!(next >= 1);
        assert_eq!(cap_long_edge(1000, cap, cap), None);
        assert_eq!(cap_long_edge(1, cap * 4, cap), None);
        // Even a tiny ratio cannot return the same or a larger edge.
        assert_eq!(cap_long_edge(2, usize::MAX, 1), Some(1));
    }

    #[test]
    fn encodes_png_at_the_long_edge_bound() {
        let encoded = encode(&frame(40, 20), 10).expect("encode");
        assert_eq!((encoded.width, encoded.height), (10, 5));
        assert_eq!(&encoded.png[..8], b"\x89PNG\r\n\x1a\n");
        assert!(encoded.png.len() <= MAX_PNG_BYTES);
        let decoded = image::load_from_memory_with_format(&encoded.png, image::ImageFormat::Png)
            .expect("decode");
        assert_eq!((decoded.width(), decoded.height()), (10, 5));
    }

    #[test]
    fn leaves_a_small_image_at_its_own_size() {
        let encoded = encode(&frame(8, 4), 1200).expect("encode");
        assert_eq!((encoded.width, encoded.height), (8, 4));
        let decoded =
            image::load_from_memory_with_format(&encoded.png, image::ImageFormat::Png).unwrap();
        assert_eq!((decoded.width(), decoded.height()), (8, 4));
    }

    #[test]
    fn converts_bgra_to_rgba_pixels() {
        let mut frame = OsrFrame::allocate(1, 1).unwrap();
        frame.bgra.copy_from_slice(&[10, 20, 30, 255]);
        let encoded = encode(&frame, 8).expect("encode");
        let decoded = image::load_from_memory_with_format(&encoded.png, image::ImageFormat::Png)
            .unwrap()
            .to_rgba8();
        assert_eq!(decoded.get_pixel(0, 0).0, [30, 20, 10, 255]);
    }
}
