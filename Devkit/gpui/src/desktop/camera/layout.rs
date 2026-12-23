#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Packing {
    I420,
    Nv12,
    Yuyv,
}

#[derive(Clone, Copy, Debug)]
pub struct Layout {
    pub width: usize,
    pub height: usize,
    pub packing: Packing,
}

#[derive(Clone, Copy, Default)]
pub struct Plane<'a> {
    pub bytes: &'a [u8],
    pub pitch: usize,
}

impl<'a> Plane<'a> {
    fn after(self, rows: usize, pitch: usize) -> Option<Self> {
        Some(Self {
            bytes: self.bytes.get(self.pitch.checked_mul(rows)?..)?,
            pitch,
        })
    }

    fn checked(self, width: usize, height: usize) -> Option<Self> {
        ((width..=16384).contains(&self.pitch) && self.bytes.len() >= self.pitch * (height - 1) + width).then_some(self)
    }

    fn copy(self, output: &mut [u8], width: usize) {
        for (source, target) in self.bytes.chunks(self.pitch).zip(output.chunks_exact_mut(width)) {
            target.copy_from_slice(&source[..width]);
        }
    }
}

enum Chroma<'a> {
    Packed,
    Interleaved(Plane<'a>),
    Separate(Plane<'a>, Plane<'a>),
}

impl Layout {
    fn valid(self) -> bool {
        [self.width, self.height]
            .into_iter()
            .all(|n| (2..=4096).contains(&n) && n.is_multiple_of(2))
    }

    pub fn required(self, pitch: usize) -> Option<usize> {
        let Self { width, height, packing } = self;
        if !self.valid() {
            return None;
        }
        let bytes = if packing == Packing::Yuyv { width * 2 } else { width };
        if pitch < bytes || pitch > 16384 {
            return None;
        }
        match packing {
            Packing::Yuyv => Some(pitch * (height - 1) + bytes),
            Packing::Nv12 => Some(pitch * (height + height / 2 - 1) + width),
            Packing::I420 if pitch.is_multiple_of(2) => Some(pitch * height + pitch / 2 * (height - 1) + width / 2),
            Packing::I420 => None,
        }
    }

    pub fn pack(self, planes: &[Plane<'_>]) -> Option<Vec<u8>> {
        let Self { width, height, packing } = self;
        let (&first, rest) = planes.split_first()?;
        let pitch = first.pitch;
        if rest.is_empty() {
            if first.bytes.len() < self.required(pitch)? {
                return None;
            }
        } else {
            if !self.valid() {
                return None;
            }
            first.checked(width, height)?;
        }
        let half = height / 2;
        let chroma = match (packing, rest) {
            (Packing::Yuyv, []) => Chroma::Packed,
            (Packing::Nv12, []) => Chroma::Interleaved(first.after(height, pitch)?),
            (Packing::I420, []) => {
                let u = first.after(height, pitch / 2)?;
                Chroma::Separate(u, u.after(half, pitch / 2)?)
            }
            (Packing::Nv12, &[uv]) => Chroma::Interleaved(uv.checked(width, half)?),
            (Packing::I420, &[u, v]) => Chroma::Separate(u.checked(width / 2, half)?, v.checked(width / 2, half)?),
            _ => return None,
        };
        let plane = width * height;
        let mut bytes = vec![0; plane + plane / 2];
        let (y, colors) = bytes.split_at_mut(plane);
        let (u, v) = colors.split_at_mut(plane / 4);
        match chroma {
            Chroma::Packed => {
                let source = first.bytes;
                for row in 0..height / 2 {
                    let start = row * 2 * pitch;
                    for col in 0..width / 2 {
                        let a = start + 4 * col;
                        let b = a + pitch;
                        let dst = row * 2 * width + 2 * col;
                        y[dst] = source[a];
                        y[dst + 1] = source[a + 2];
                        y[dst + width] = source[b];
                        y[dst + width + 1] = source[b + 2];
                        let pair = row * (width / 2) + col;
                        u[pair] = source[a + 1].midpoint(source[b + 1]);
                        v[pair] = source[a + 3].midpoint(source[b + 3]);
                    }
                }
            }
            Chroma::Separate(a, b) => {
                first.copy(y, width);
                a.copy(u, width / 2);
                b.copy(v, width / 2);
            }
            Chroma::Interleaved(uv) => {
                first.copy(y, width);
                for (i, row) in uv.bytes.chunks(uv.pitch).take(half).enumerate() {
                    for (j, pair) in row[..width].chunks_exact(2).enumerate() {
                        let offset = i * (width / 2) + j;
                        u[offset] = pair[0];
                        v[offset] = pair[1];
                    }
                }
            }
        }
        Some(bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn last_row_needs_pixels_but_no_padding() {
        for (packing, pitch, source) in [
            (
                Packing::I420,
                6,
                vec![1, 2, 3, 4, 0, 0, 5, 6, 7, 8, 0, 0, 9, 10, 0, 11, 12],
            ),
            (
                Packing::Nv12,
                6,
                vec![1, 2, 3, 4, 0, 0, 5, 6, 7, 8, 0, 0, 9, 11, 10, 12],
            ),
            (
                Packing::Yuyv,
                10,
                vec![1, 8, 2, 10, 3, 9, 4, 11, 0, 0, 5, 10, 6, 12, 7, 11, 8, 13],
            ),
        ] {
            let layout = Layout {
                width: 4,
                height: 2,
                packing,
            };
            assert_eq!(layout.required(pitch), Some(source.len()));
            for n in 0..source.len() {
                assert!(
                    layout
                        .pack(&[Plane {
                            bytes: &source[..n],
                            pitch
                        }])
                        .is_none()
                );
            }
            assert_eq!(
                layout.pack(&[Plane { bytes: &source, pitch }]),
                Some((1..=12).collect())
            );
        }
    }

    #[test]
    fn separate_planes_use_independent_pitches() {
        let planar = Layout {
            width: 4,
            height: 4,
            packing: Packing::I420,
        };
        let nv12 = Layout {
            packing: Packing::Nv12,
            ..planar
        };
        let y = Plane {
            bytes: &[1, 2, 3, 4, 0, 5, 6, 7, 8, 0, 9, 10, 11, 12, 0, 13, 14, 15, 16],
            pitch: 5,
        };
        let u = Plane {
            bytes: &[17, 18, 0, 19, 20],
            pitch: 3,
        };
        let v = Plane {
            bytes: &[21, 22, 0, 0, 23, 24],
            pitch: 4,
        };
        let uv = Plane {
            bytes: &[17, 21, 18, 22, 0, 19, 23, 20, 24],
            pitch: 5,
        };
        assert_eq!(planar.pack(&[y, u, v]), Some((1..=24).collect()));
        assert_eq!(nv12.pack(&[y, uv]), Some((1..=24).collect()));
        assert!(planar.pack(&[y, u]).is_none());
        assert!(nv12.pack(&[y, u, v]).is_none());
        assert!(
            nv12.pack(&[
                y,
                Plane {
                    pitch: usize::MAX,
                    ..uv
                }
            ])
            .is_none()
        );
        for mut input in [vec![y, u, v], vec![y, uv]] {
            let layout = if input.len() == 3 { planar } else { nv12 };
            for index in 0..input.len() {
                let bytes = input[index].bytes;
                for size in 0..bytes.len() {
                    input[index].bytes = &bytes[..size];
                    assert!(layout.pack(&input).is_none());
                }
                input[index].bytes = bytes;
            }
        }
    }

    #[test]
    fn refuse_unsupported_shapes_before_allocating() {
        for packing in [Packing::I420, Packing::Nv12, Packing::Yuyv] {
            let layout = Layout {
                width: 640,
                height: 480,
                packing,
            };
            for bad in [0, 1, 3, 4097, usize::MAX] {
                assert!(Layout { width: bad, ..layout }.required(1280).is_none());
                assert!(Layout { height: bad, ..layout }.required(1280).is_none());
            }
            for pitch in [639, 0, 16385, usize::MAX] {
                assert!(layout.required(pitch).is_none());
            }
        }
    }
}
