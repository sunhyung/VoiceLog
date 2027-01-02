// Runs TinyASR over one 16 kHz mono WAV file and prints word-level JSON for VoiceLog.
//
//   voicelog-tinyasr --asr ko.tzf --vad silero_vad.onnx [--para tinypar.tpar] \
//       --lang ko [--beam 4] [--threads 4] [--phrase "GitHub"]... input.wav
//
// Output: {"words":[{"text":"안녕하세요","start":0.12,"end":0.54,"join":false}, ...]}
//
// The WAV is streamed in 1-second chunks instead of being loaded into memory, so an
// hour-long meeting does not need hundreds of megabytes of RAM on top of the model.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::time::Instant;

struct WavInfo {
    data_offset: u64,
    data_size: u64,
    is_float: bool,
    bytes_per_sample: usize,
}

fn parse_wav(path: &str) -> Result<WavInfo, String> {
    let mut file = File::open(path).map_err(|e| e.to_string())?;
    let file_len = file.metadata().map_err(|e| e.to_string())?.len();
    let mut riff = [0u8; 12];
    file.read_exact(&mut riff).map_err(|_| "truncated WAV header".to_string())?;
    if &riff[0..4] != b"RIFF" || &riff[8..12] != b"WAVE" {
        return Err("not a RIFF/WAVE file".into());
    }

    let mut audio_format = 0u16;
    let mut channels = 0u16;
    let mut rate = 0u32;
    let mut bits = 0u16;
    let mut data_offset = None;
    let mut data_size = 0u64;

    loop {
        let mut hdr = [0u8; 8];
        match file.read_exact(&mut hdr) {
            Ok(()) => {}
            Err(_) => break,
        }
        let id = &hdr[0..4];
        let size = u32::from_le_bytes([hdr[4], hdr[5], hdr[6], hdr[7]]) as u64;
        let body_start = file.stream_position().map_err(|e| e.to_string())?;
        if id == b"fmt " {
            if size < 16 {
                return Err("truncated fmt chunk".into());
            }
            let mut body = vec![0u8; size.min(64) as usize];
            file.read_exact(&mut body).map_err(|e| e.to_string())?;
            audio_format = u16::from_le_bytes([body[0], body[1]]);
            channels = u16::from_le_bytes([body[2], body[3]]);
            rate = u32::from_le_bytes([body[4], body[5], body[6], body[7]]);
            bits = u16::from_le_bytes([body[14], body[15]]);
            // WAVE_FORMAT_EXTENSIBLE: the real format is the first 2 bytes of the subformat GUID.
            if audio_format == 0xFFFE && body.len() >= 26 {
                audio_format = u16::from_le_bytes([body[24], body[25]]);
            }
            file.seek(SeekFrom::Start(body_start + size + (size & 1)))
                .map_err(|e| e.to_string())?;
        } else if id == b"data" {
            data_offset = Some(body_start);
            data_size = size.min(file_len.saturating_sub(body_start));
            break;
        } else {
            let next = (body_start + size + (size & 1)).min(file_len);
            file.seek(SeekFrom::Start(next)).map_err(|e| e.to_string())?;
            if next >= file_len {
                break;
            }
        }
    }

    let data_offset = data_offset.ok_or("no data chunk")?;
    if channels != 1 || rate != 16000 {
        return Err(format!(
            "need mono 16 kHz audio, got channels={channels} rate={rate}"
        ));
    }
    let (is_float, bytes_per_sample) = match (audio_format, bits) {
        (1, 16) => (false, 2usize),
        (3, 32) => (true, 4usize),
        _ => {
            return Err(format!(
                "need 16-bit PCM or 32-bit float WAV, got format={audio_format} bits={bits}"
            ))
        }
    };
    Ok(WavInfo {
        data_offset,
        data_size,
        is_float,
        bytes_per_sample,
    })
}

fn escape_json(s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut asr = String::new();
    let mut vad = String::new();
    let mut para: Option<String> = None;
    let mut lang = String::new();
    let mut beam = 4usize;
    let mut threads = 1usize;
    let mut phrases: Vec<String> = vec![];
    let mut input = String::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--asr" if i + 1 < args.len() => {
                asr = args[i + 1].clone();
                i += 2;
            }
            "--vad" if i + 1 < args.len() => {
                vad = args[i + 1].clone();
                i += 2;
            }
            "--para" if i + 1 < args.len() => {
                para = Some(args[i + 1].clone());
                i += 2;
            }
            "--lang" if i + 1 < args.len() => {
                lang = args[i + 1].clone();
                i += 2;
            }
            "--beam" if i + 1 < args.len() => {
                beam = args[i + 1].parse().unwrap_or(4);
                i += 2;
            }
            "--threads" if i + 1 < args.len() => {
                threads = args[i + 1].parse().unwrap_or(1);
                i += 2;
            }
            "--phrase" if i + 1 < args.len() => {
                let phrase = args[i + 1].trim().to_string();
                if !phrase.is_empty() {
                    phrases.push(phrase);
                }
                i += 2;
            }
            other => {
                input = other.to_string();
                i += 1;
            }
        }
    }
    if asr.is_empty() || vad.is_empty() || input.is_empty() || lang.is_empty() {
        eprintln!(
            "usage: voicelog-tinyasr --asr M --vad V [--para P] --lang ko [--beam 4] [--threads N] [--phrase TERM]... file.wav"
        );
        std::process::exit(2);
    }

    let wav = match parse_wav(&input) {
        Ok(w) => w,
        Err(e) => {
            eprintln!("wav error: {e}");
            std::process::exit(1);
        }
    };

    let started = Instant::now();
    let mut models = match tinyasr::Models::load_file(&asr, &vad) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("model load error: {e}");
            std::process::exit(1);
        }
    };
    if let Some(p) = &para {
        if let Err(e) = models.set_para_file(Some(std::path::Path::new(p))) {
            eprintln!("para load error: {e}");
            std::process::exit(1);
        }
    }
    models.set_threads(threads);

    let mut tr = match tinyasr::Transcription::new(&models, &lang, beam) {
        Ok(t) => t,
        Err(e) => {
            eprintln!("transcription init error: {e}");
            std::process::exit(1);
        }
    };
    if !phrases.is_empty() {
        let refs: Vec<&str> = phrases.iter().map(|s| s.as_str()).collect();
        tr.set_context_phrases(&refs, 0.0);
    }

    let mut file = match File::open(&input) {
        Ok(f) => f,
        Err(e) => {
            eprintln!("open error: {e}");
            std::process::exit(1);
        }
    };
    if let Err(e) = file.seek(SeekFrom::Start(wav.data_offset)) {
        eprintln!("seek error: {e}");
        std::process::exit(1);
    }

    let chunk_samples = 16000usize;
    let chunk_bytes = chunk_samples * wav.bytes_per_sample;
    let mut remaining = wav.data_size as usize;
    let mut bytes = vec![0u8; chunk_bytes];
    let mut samples = Vec::with_capacity(chunk_samples);
    let mut words: Vec<(String, f32, f32, bool)> = vec![];

    // Drain ready pieces as audio is fed in, so emitted words do not accumulate in memory
    // for a long recording.
    let drain = |tr: &mut tinyasr::Transcription,
                     words: &mut Vec<(String, f32, f32, bool)>| {
        while let Some(ws) = tr.next() {
            for w in ws {
                words.push((w.text, w.start, w.end, w.join));
            }
        }
    };

    while remaining >= wav.bytes_per_sample {
        let want = remaining.min(chunk_bytes) / wav.bytes_per_sample * wav.bytes_per_sample;
        let mut filled = 0usize;
        while filled < want {
            match file.read(&mut bytes[filled..want]) {
                Ok(0) => break,
                Ok(n) => filled += n,
                Err(e) => {
                    eprintln!("read error: {e}");
                    std::process::exit(1);
                }
            }
        }
        if filled < wav.bytes_per_sample {
            break;
        }
        let count = filled / wav.bytes_per_sample;
        samples.clear();
        if wav.is_float {
            for b in bytes[..filled].chunks_exact(4) {
                samples.push(f32::from_le_bytes([b[0], b[1], b[2], b[3]]));
            }
        } else {
            for b in bytes[..filled].chunks_exact(2) {
                samples.push(i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.0);
            }
        }
        debug_assert_eq!(samples.len(), count);
        tr.push(&samples);
        drain(&mut tr, &mut words);
        remaining = remaining.saturating_sub(filled);
    }
    tr.finish();
    drain(&mut tr, &mut words);

    let json_words: Vec<String> = words
        .iter()
        .map(|(text, start, end, join)| {
            format!(
                "{{\"text\":\"{}\",\"start\":{:.2},\"end\":{:.2},\"join\":{}}}",
                escape_json(text),
                start,
                end,
                join
            )
        })
        .collect();
    eprintln!(
        "loaded+decoded {} word(s) in {:.2}s",
        words.len(),
        started.elapsed().as_secs_f64()
    );
    println!("{{\"words\":[{}]}}", json_words.join(","));
}
