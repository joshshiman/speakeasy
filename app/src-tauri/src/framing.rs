//! Line framing for the helper's stdout.
//!
//! The protocol is one JSON object per line with no framing header, so the only
//! thing that can go wrong at this layer is where a line ends. A pipe read is
//! not a message: it can stop mid-object, or carry twenty objects, and a
//! `BufRead::lines()` that quietly yields nothing on an oversized or malformed
//! line is how v1 ended up with a pane that froze with no explanation.
//!
//! So: bytes in, complete frames out, and an oversized line is *reported* and
//! dropped rather than silently swallowing everything after it.

/// A complete message, or the news that one was too big to be a message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Frame {
    /// One line, without its terminator.
    Line(String),
    /// A line longer than the cap. It is discarded and framing resumes at the
    /// next newline, so one runaway line cannot poison the stream forever.
    Oversize { bytes: usize, preview: String },
}

/// How much of an oversized line is kept for the log.
const PREVIEW_BYTES: usize = 80;

/// Byte-at-a-time line splitter that survives partial reads.
#[derive(Debug, Clone)]
pub struct LineFramer {
    /// Bytes of the line currently being assembled.
    buffer: Vec<u8>,
    max_line: usize,
    /// Bytes already thrown away while skipping the rest of an oversized line.
    /// Non-zero means "inside an oversized line, waiting for its newline".
    discarding: usize,
    /// The start of the discarded line, for an error message that names it.
    preview: String,
}

impl LineFramer {
    /// `max_line` is the longest line accepted, in bytes, terminator excluded.
    pub fn new(max_line: usize) -> Self {
        Self { buffer: Vec::new(), max_line, discarding: 0, preview: String::new() }
    }

    pub fn max_line(&self) -> usize {
        self.max_line
    }

    /// Feed the bytes of one read. Returns every frame that completed.
    pub fn push(&mut self, mut chunk: &[u8]) -> Vec<Frame> {
        let mut frames = Vec::new();
        while !chunk.is_empty() {
            if let Some(position) = chunk.iter().position(|byte| *byte == b'\n') {
                let (head, rest) = chunk.split_at(position);
                chunk = &rest[1..];

                if self.discarding > 0 {
                    // The newline ends the line we gave up on.
                    frames.push(self.take_oversize(head.len()));
                    continue;
                }

                let total = self.buffer.len() + head.len();
                if total > self.max_line {
                    let preview = self.preview_then(head);
                    self.buffer.clear();
                    frames.push(Frame::Oversize { bytes: total, preview });
                    continue;
                }

                self.buffer.extend_from_slice(head);
                if let Some(frame) = self.take_line() {
                    frames.push(frame);
                }
            } else {
                if self.discarding > 0 {
                    self.discarding += chunk.len();
                    append_preview(&mut self.preview, chunk);
                } else if self.buffer.len() + chunk.len() > self.max_line {
                    // Start discarding: remember how much we have and keep a
                    // short prefix so the log can say what it was.
                    let mut preview = String::new();
                    append_preview(&mut preview, &self.buffer);
                    append_preview(&mut preview, chunk);
                    self.discarding = self.buffer.len() + chunk.len();
                    self.preview = preview;
                    self.buffer.clear();
                } else {
                    self.buffer.extend_from_slice(chunk);
                }
                chunk = &[];
            }
        }
        frames
    }

    /// Called at end of stream: a helper that exits without a final newline
    /// still gets its last message parsed. Anything mid-discard is reported.
    pub fn flush(&mut self) -> Vec<Frame> {
        let mut frames = Vec::new();
        if self.discarding > 0 {
            frames.push(self.take_oversize(0));
        }
        if let Some(frame) = self.take_line() {
            frames.push(frame);
        }
        frames
    }

    fn take_line(&mut self) -> Option<Frame> {
        if self.buffer.is_empty() {
            return None;
        }
        let bytes = std::mem::take(&mut self.buffer);
        let text = String::from_utf8_lossy(&bytes);
        // Tolerate a CRLF writer; the contract says "\n" but being strict here
        // would reject every line of a helper built with a Windows editor.
        let text = text.strip_suffix('\r').unwrap_or(&text);
        if text.trim().is_empty() {
            // Blank lines are keep-alives, not messages.
            return None;
        }
        Some(Frame::Line(text.to_string()))
    }

    fn take_oversize(&mut self, trailing: usize) -> Frame {
        let bytes = self.discarding + trailing;
        self.discarding = 0;
        let preview = std::mem::take(&mut self.preview);
        Frame::Oversize { bytes, preview }
    }

    /// The message was too long only because of this terminator chunk; the
    /// preview has to include what came before it.
    fn preview_then(&mut self, head: &[u8]) -> String {
        let mut preview = std::mem::take(&mut self.preview);
        append_preview(&mut preview, head);
        preview
    }
}

/// Keep at most `PREVIEW_BYTES` of a discarded line, lossily.
fn append_preview(preview: &mut String, bytes: &[u8]) {
    if preview.len() >= PREVIEW_BYTES {
        return;
    }
    let room = PREVIEW_BYTES - preview.len();
    let take = bytes.len().min(room);
    preview.push_str(&String::from_utf8_lossy(&bytes[..take]));
}

impl Default for LineFramer {
    /// 8 MiB. A snapshot of a few hundred cards is orders of magnitude smaller;
    /// anything past this is a broken writer, not a big deck.
    fn default() -> Self {
        Self::new(8 * 1024 * 1024)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lines(frames: Vec<Frame>) -> Vec<String> {
        frames
            .into_iter()
            .map(|frame| match frame {
                Frame::Line(line) => line,
                Frame::Oversize { bytes, .. } => panic!("unexpected oversized frame: {bytes} bytes"),
            })
            .collect()
    }

    #[test]
    fn a_partial_line_yields_nothing_until_its_newline() {
        let mut framer = LineFramer::new(1024);
        assert!(framer.push(br#"{"id":1,"#).is_empty());
        assert!(framer.push(br#""ok":true}"#).is_empty());
        assert_eq!(lines(framer.push(b"\n")), vec![r#"{"id":1,"ok":true}"#]);
    }

    #[test]
    fn several_messages_in_one_read_come_back_in_order() {
        let mut framer = LineFramer::new(1024);
        let frames = framer.push(b"one\ntwo\nthree\n");
        assert_eq!(lines(frames), vec!["one", "two", "three"]);
        assert!(framer.push(b"").is_empty());
    }

    #[test]
    fn a_trailing_partial_message_survives_the_next_read() {
        let mut framer = LineFramer::new(1024);
        assert_eq!(lines(framer.push(b"one\ntw")), vec!["one"]);
        assert_eq!(lines(framer.push(b"o\n")), vec!["two"]);
    }

    #[test]
    fn an_oversized_line_is_dropped_and_framing_resumes() {
        let mut framer = LineFramer::new(8);
        // 20 bytes, no newline: the framer gives up on it immediately.
        assert!(framer.push(b"01234567890123456789").is_empty());
        let frames = framer.push(b"6789\nok\n");
        match &frames[0] {
            Frame::Oversize { bytes, preview } => {
                assert_eq!(*bytes, 24, "the whole line is counted");
                assert!(preview.starts_with("0123456789"), "preview was {preview:?}");
            }
            other => panic!("expected an oversize frame, got {other:?}"),
        }
        assert_eq!(lines(frames[1..].to_vec()), vec!["ok"]);
    }

    #[test]
    fn an_oversized_line_that_completes_inside_one_read_is_still_dropped() {
        let mut framer = LineFramer::new(4);
        let frames = framer.push(b"123456\nok\n");
        assert_eq!(frames.len(), 2);
        assert!(matches!(frames[0], Frame::Oversize { bytes: 6, .. }));
        assert_eq!(lines(frames[1..].to_vec()), vec!["ok"]);
    }

    #[test]
    fn a_runaway_line_at_end_of_stream_is_reported_by_flush() {
        let mut framer = LineFramer::new(4);
        assert!(framer.push(b"123456789").is_empty());
        let frames = framer.flush();
        assert!(matches!(frames[0], Frame::Oversize { bytes: 9, .. }));
        assert_eq!(frames.len(), 1, "nothing else was buffered");
    }

    #[test]
    fn a_final_line_without_a_newline_is_still_delivered() {
        let mut framer = LineFramer::new(64);
        assert!(framer.push(b"{\"event\":\"openEditor\"}").is_empty());
        assert_eq!(lines(framer.flush()), vec![r#"{"event":"openEditor"}"#]);
        assert!(framer.flush().is_empty(), "flush is not repeatable");
    }

    #[test]
    fn blank_lines_and_crlf_are_handled() {
        let mut framer = LineFramer::new(64);
        assert_eq!(lines(framer.push(b"\n\r\n{}\r\n")), vec!["{}"]);
    }

    #[test]
    fn invalid_utf8_does_not_lose_the_following_message() {
        let mut framer = LineFramer::new(64);
        let frames = framer.push(b"\xff\xfe\nok\n");
        assert_eq!(frames.len(), 2);
        assert_eq!(lines(frames[1..].to_vec()), vec!["ok"]);
    }

    #[test]
    fn the_default_cap_is_large_enough_for_real_snapshots() {
        assert_eq!(LineFramer::default().max_line(), 8 * 1024 * 1024);
    }
}
