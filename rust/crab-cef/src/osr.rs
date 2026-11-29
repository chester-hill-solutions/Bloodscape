//! Off-screen (windowless) rendering primitives for CEF.
//!
//! These types are plain data: they validate a windowless viewport, describe
//! the BGRA buffer CEF hands to `CefRenderHandler::OnPaint`, and hold one full
//! frame at a time. No CEF API is touched here, so the module is testable
//! without a live framework.
//!
//! The pinned CEF software OSR contract (`cef_render_handler.h`):
//!
//! - `GetViewRect` answers in view DIP coordinates and must be non-empty.
//! - `GetScreenInfo` reports the device scale factor used to scale paint.
//! - `OnPaint` receives `width * height * 4` bytes of BGRA with an upper-left
//!   origin. There is no row padding, so the stride is always `width * 4`.

/// Bytes per pixel in CEF's software OSR paint buffer (BGRA).
pub const BYTES_PER_PIXEL: usize = 4;
/// Lowest accepted device scale factor.
pub const MIN_DEVICE_SCALE: f64 = 0.1;
/// Highest accepted device scale factor.
pub const MAX_DEVICE_SCALE: f64 = 4.0;

/// Logical size and device scale for one windowless browser.
///
/// Width and height are in view DIP (logical points), matching `GetViewRect`.
/// The device scale is applied when predicting the paint buffer size, because
/// `OnPaint` delivers device pixels.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct OsrViewport {
    pub width: i32,
    pub height: i32,
    pub device_scale: f64,
}

impl OsrViewport {
    /// Build a validated viewport.
    pub fn new(width: i32, height: i32, device_scale: f64) -> Result<Self, OsrError> {
        let viewport = Self {
            width,
            height,
            device_scale,
        };
        viewport.validate()?;
        Ok(viewport)
    }

    /// Reject a viewport that cannot describe a non-empty paint surface.
    pub fn validate(&self) -> Result<(), OsrError> {
        if self.width <= 0 {
            return Err(OsrError::NonPositiveWidth(self.width));
        }
        if self.height <= 0 {
            return Err(OsrError::NonPositiveHeight(self.height));
        }
        // `contains` is already false for NaN, but reject it explicitly so the
        // intent survives a later rewrite of this check.
        if !self.device_scale.is_finite()
            || !(MIN_DEVICE_SCALE..=MAX_DEVICE_SCALE).contains(&self.device_scale)
        {
            return Err(OsrError::InvalidDeviceScale(self.device_scale));
        }
        Ok(())
    }

    /// The rectangle `GetViewRect` reports: `(x, y, width, height)` in DIP.
    pub fn view_rect(&self) -> (i32, i32, i32, i32) {
        (0, 0, self.width, self.height)
    }

    /// Width of the paint buffer in device pixels.
    pub fn pixel_width(&self) -> Result<i32, OsrError> {
        self.validate()?;
        scaled_dimension(self.width, self.device_scale)
    }

    /// Height of the paint buffer in device pixels.
    pub fn pixel_height(&self) -> Result<i32, OsrError> {
        self.validate()?;
        scaled_dimension(self.height, self.device_scale)
    }
}

/// One full BGRA frame received from `OnPaint`.
///
/// Frames are always tightly packed (`stride == width * 4`, upper-left
/// origin). Construction validates both the stride and the buffer length so a
/// partially written or padded buffer cannot be mistaken for a frame.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct OsrFrame {
    pub width: i32,
    pub height: i32,
    pub stride: usize,
    pub bgra: Vec<u8>,
}

impl OsrFrame {
    /// Wrap an existing buffer after validating its layout.
    pub fn new(width: i32, height: i32, stride: usize, bgra: Vec<u8>) -> Result<Self, OsrError> {
        let (expected_stride, expected_len) = frame_layout(width, height)?;
        if stride != expected_stride {
            return Err(OsrError::InvalidStride {
                expected: expected_stride,
                actual: stride,
            });
        }
        if bgra.len() != expected_len {
            return Err(OsrError::InvalidByteLength {
                expected: expected_len,
                actual: bgra.len(),
            });
        }
        Ok(Self {
            width,
            height,
            stride,
            bgra,
        })
    }

    /// Allocate a zeroed frame for the given device-pixel size.
    pub fn allocate(width: i32, height: i32) -> Result<Self, OsrError> {
        let (stride, byte_len) = frame_layout(width, height)?;
        Ok(Self {
            width,
            height,
            stride,
            bgra: vec![0; byte_len],
        })
    }

    /// Allocate a frame and copy `src` into it.
    pub fn from_bgra(width: i32, height: i32, src: &[u8]) -> Result<Self, OsrError> {
        let mut frame = Self::allocate(width, height)?;
        frame.copy_from_bgra(src)?;
        Ok(frame)
    }

    /// Replace this frame's pixels with `src`.
    ///
    /// The source must be exactly one tightly packed frame. A wrong-length
    /// source is rejected instead of being clipped, because a partial copy
    /// would leave stale pixels from the previous frame.
    pub fn copy_from_bgra(&mut self, src: &[u8]) -> Result<(), OsrError> {
        let expected = self.bgra.len();
        if src.len() != expected {
            return Err(OsrError::InvalidByteLength {
                expected,
                actual: src.len(),
            });
        }
        self.bgra.copy_from_slice(src);
        Ok(())
    }

    /// True when the frame already has the given device-pixel size.
    pub fn has_size(&self, width: i32, height: i32) -> bool {
        self.width == width && self.height == height
    }

    /// Number of pixel bytes in this frame.
    pub fn byte_len(&self) -> usize {
        self.bgra.len()
    }
}

/// Expected paint buffer size, in bytes, for one viewport.
///
/// This is a preflight: CEF reports the authoritative `width` and `height` in
/// `OnPaint`, which can lag a resize. Both are device pixels.
pub fn frame_size(viewport: OsrViewport) -> Result<usize, OsrError> {
    frame_bytes(viewport.pixel_width()?, viewport.pixel_height()?)
}

/// Create a validated viewport only to size a buffer from CEF's own dimensions.
pub(crate) fn frame_bytes(width: i32, height: i32) -> Result<usize, OsrError> {
    frame_layout(width, height).map(|(_, byte_len)| byte_len)
}

/// `(stride, byte_len)` for a tightly packed BGRA frame.
fn frame_layout(width: i32, height: i32) -> Result<(usize, usize), OsrError> {
    if width <= 0 {
        return Err(OsrError::NonPositiveWidth(width));
    }
    if height <= 0 {
        return Err(OsrError::NonPositiveHeight(height));
    }
    let stride = (width as usize)
        .checked_mul(BYTES_PER_PIXEL)
        .ok_or(OsrError::DimensionOverflow)?;
    let byte_len = stride
        .checked_mul(height as usize)
        .ok_or(OsrError::DimensionOverflow)?;
    Ok((stride, byte_len))
}

/// Convert a DIP dimension to device pixels, never below one pixel.
fn scaled_dimension(dip: i32, scale: f64) -> Result<i32, OsrError> {
    let pixels = ((dip as f64) * scale).round().max(1.0);
    if pixels > i32::MAX as f64 {
        return Err(OsrError::DimensionOverflow);
    }
    Ok(pixels as i32)
}

/// Viewport or frame layout failures.
#[derive(Clone, Debug, PartialEq)]
pub enum OsrError {
    NonPositiveWidth(i32),
    NonPositiveHeight(i32),
    InvalidDeviceScale(f64),
    InvalidStride { expected: usize, actual: usize },
    InvalidByteLength { expected: usize, actual: usize },
    DimensionOverflow,
}

impl std::fmt::Display for OsrError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NonPositiveWidth(width) => {
                write!(f, "off-screen viewport width must be positive, got {width}")
            }
            Self::NonPositiveHeight(height) => {
                write!(f, "off-screen viewport height must be positive, got {height}")
            }
            Self::InvalidDeviceScale(scale) => write!(
                f,
                "off-screen device scale must be finite and between {MIN_DEVICE_SCALE} and {MAX_DEVICE_SCALE}, got {scale}"
            ),
            Self::InvalidStride { expected, actual } => write!(
                f,
                "off-screen frame stride must be {expected} bytes, got {actual}"
            ),
            Self::InvalidByteLength { expected, actual } => write!(
                f,
                "off-screen frame must be {expected} bytes, got {actual}"
            ),
            Self::DimensionOverflow => {
                f.write_str("off-screen frame dimensions exceed the supported byte size")
            }
        }
    }
}

impl std::error::Error for OsrError {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_a_representative_viewport_and_reports_its_view_rect() {
        let viewport = OsrViewport::new(1280, 800, 2.0).unwrap();
        assert_eq!(viewport.view_rect(), (0, 0, 1280, 800));
        assert_eq!(viewport.validate(), Ok(()));
        assert_eq!(viewport.pixel_width(), Ok(2560));
        assert_eq!(viewport.pixel_height(), Ok(1600));
    }

    #[test]
    fn rejects_non_positive_dimensions() {
        assert_eq!(
            OsrViewport::new(0, 800, 1.0),
            Err(OsrError::NonPositiveWidth(0))
        );
        assert_eq!(
            OsrViewport::new(-4, 800, 1.0),
            Err(OsrError::NonPositiveWidth(-4))
        );
        assert_eq!(
            OsrViewport::new(1280, 0, 1.0),
            Err(OsrError::NonPositiveHeight(0))
        );
        assert_eq!(
            OsrViewport::new(1280, -1, 1.0),
            Err(OsrError::NonPositiveHeight(-1))
        );
    }

    #[test]
    fn rejects_device_scales_outside_the_supported_range() {
        for scale in [0.0, -1.0, 0.09, 4.01, f64::INFINITY, f64::NEG_INFINITY] {
            assert_eq!(
                OsrViewport::new(1280, 800, scale),
                Err(OsrError::InvalidDeviceScale(scale)),
                "scale {scale} should be rejected"
            );
        }
        // NaN never compares equal to itself, so match it structurally.
        assert!(matches!(
            OsrViewport::new(1280, 800, f64::NAN),
            Err(OsrError::InvalidDeviceScale(scale)) if scale.is_nan()
        ));
        for scale in [MIN_DEVICE_SCALE, 1.0, 1.5, 2.0, MAX_DEVICE_SCALE] {
            assert_eq!(
                OsrViewport::new(1280, 800, scale).map(|v| v.device_scale),
                Ok(scale)
            );
        }
    }

    #[test]
    fn frame_size_tracks_device_scale() {
        assert_eq!(
            frame_size(OsrViewport::new(800, 600, 1.0).unwrap()),
            Ok(1_920_000)
        );
        assert_eq!(
            frame_size(OsrViewport::new(800, 600, 2.0).unwrap()),
            Ok(7_680_000)
        );
        assert_eq!(frame_size(OsrViewport::new(1, 1, 0.1).unwrap()), Ok(4));
        assert_eq!(
            frame_size(OsrViewport {
                width: 0,
                height: 600,
                device_scale: 1.0,
            }),
            Err(OsrError::NonPositiveWidth(0))
        );
    }

    #[test]
    fn rejects_device_pixel_sizes_that_cannot_be_represented() {
        // 2^31-1 DIP at 4x is far beyond a positive i32 pixel width.
        let viewport = OsrViewport {
            width: i32::MAX,
            height: 1,
            device_scale: MAX_DEVICE_SCALE,
        };
        assert_eq!(frame_size(viewport), Err(OsrError::DimensionOverflow));
    }

    #[test]
    fn frame_constructor_rejects_a_stride_that_is_not_width_times_four() {
        let bytes = vec![0; 8 * 4 * 4];
        for stride in [0, 8 * 4 - 1, 8 * 4 + 4] {
            assert_eq!(
                OsrFrame::new(8, 4, stride, bytes.clone()),
                Err(OsrError::InvalidStride {
                    expected: 8 * 4,
                    actual: stride,
                })
            );
        }
        let frame = OsrFrame::new(8, 4, 8 * 4, bytes).unwrap();
        assert_eq!(frame.stride, 8 * 4);
        assert_eq!(frame.byte_len(), 8 * 4 * 4);
    }

    #[test]
    fn frame_constructor_rejects_a_buffer_of_the_wrong_length() {
        for len in [0, 8 * 4 * 4 - 1, 8 * 4 * 4 + 1] {
            assert_eq!(
                OsrFrame::new(8, 4, 8 * 4, vec![0; len]),
                Err(OsrError::InvalidByteLength {
                    expected: 8 * 4 * 4,
                    actual: len,
                })
            );
        }
    }

    #[test]
    fn frame_constructor_rejects_non_positive_dimensions() {
        assert_eq!(
            OsrFrame::new(0, 4, 0, Vec::new()),
            Err(OsrError::NonPositiveWidth(0))
        );
        assert_eq!(
            OsrFrame::new(8, 0, 8 * 4, Vec::new()),
            Err(OsrError::NonPositiveHeight(0))
        );
        assert_eq!(
            OsrFrame::allocate(-1, 4),
            Err(OsrError::NonPositiveWidth(-1))
        );
    }

    #[test]
    fn allocated_frames_are_zeroed_and_tightly_packed() {
        let frame = OsrFrame::allocate(640, 480).unwrap();
        assert_eq!(frame.width, 640);
        assert_eq!(frame.height, 480);
        assert_eq!(frame.stride, 640 * 4);
        assert_eq!(frame.byte_len(), 640 * 4 * 480);
        assert!(frame.bgra.iter().all(|byte| *byte == 0));
        assert!(frame.has_size(640, 480));
        assert!(!frame.has_size(641, 480));
    }

    #[test]
    fn copy_from_bgra_replaces_every_byte_of_a_matching_frame() {
        let mut frame = OsrFrame::allocate(2, 2).unwrap();
        let source: Vec<u8> = (0..16).collect();
        assert_eq!(frame.copy_from_bgra(&source), Ok(()));
        assert_eq!(frame.bgra, source);

        let replacement = vec![0xAB; 16];
        assert_eq!(frame.copy_from_bgra(&replacement), Ok(()));
        assert_eq!(frame.bgra, replacement);
    }

    #[test]
    fn copy_from_bgra_rejects_wrong_length_sources_without_partial_copies() {
        let mut frame = OsrFrame::allocate(2, 2).unwrap();
        frame.copy_from_bgra(&[1; 16]).unwrap();
        for len in [0, 15, 17] {
            assert_eq!(
                frame.copy_from_bgra(&vec![2; len]),
                Err(OsrError::InvalidByteLength {
                    expected: 16,
                    actual: len,
                })
            );
            assert_eq!(frame.bgra, vec![1; 16]);
        }
    }

    #[test]
    fn from_bgra_copies_one_exact_frame() {
        let source = vec![7; 2 * 3 * BYTES_PER_PIXEL];
        let frame = OsrFrame::from_bgra(2, 3, &source).unwrap();
        assert_eq!(frame.bgra, source);
        assert_eq!(frame.stride, 2 * BYTES_PER_PIXEL);
        assert_eq!(
            OsrFrame::from_bgra(2, 3, &[0; 4]),
            Err(OsrError::InvalidByteLength {
                expected: 2 * 3 * BYTES_PER_PIXEL,
                actual: 4,
            })
        );
    }
}
