//! A native (non-wasm) device driven over stdin/stdout, used by
//! `scripts/web-roundtrip.mjs` to check that the WebAssembly build and the
//! native build interoperate.
//!
//! One command per line, arguments separated by spaces, bytes in lowercase
//! hex. Every command answers with one line: `ok [values...]` or
//! `err <message>`.
//!
//! ```text
//! new <user_id> <device_id>        -> ok
//! key_package                      -> ok <kp>
//! join <welcome>                   -> ok <group_id> <epoch>
//! encrypt <group_id> <plaintext>   -> ok <message>
//! process <group_id> <message>     -> ok application <plaintext> <user> <device>
//!                                   | ok commit <new_epoch> <self_removed 0|1>
//!                                   | ok own | ok stale <epoch>
//! epoch <group_id>                 -> ok <epoch>
//! active <group_id>                -> ok <0|1>
//! ```

use std::io::{self, BufRead, Write};

use breuer_crypto::{Device, ProcessedMessage};

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn unhex(s: &str) -> Result<Vec<u8>, String> {
    if !s.len().is_multiple_of(2) {
        return Err("odd hex length".into());
    }
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&s[i..i + 2], 16).map_err(|e| e.to_string()))
        .collect()
}

fn arg<'a>(args: &[&'a str], i: usize) -> Result<&'a str, String> {
    args.get(i)
        .copied()
        .ok_or_else(|| "missing argument".into())
}

fn run(device: &mut Option<Device>, line: &str) -> Result<String, String> {
    let args: Vec<&str> = line.split_whitespace().collect();
    let cmd = arg(&args, 0)?;
    if cmd == "new" {
        *device = Some(Device::new(arg(&args, 1)?, arg(&args, 2)?).map_err(|e| e.to_string())?);
        return Ok(String::new());
    }
    let d = device.as_mut().ok_or("no device yet")?;
    let e = |e: breuer_crypto::CryptoError| e.to_string();
    Ok(match cmd {
        "key_package" => hex(&d.generate_key_packages(1).map_err(e)?.remove(0)),
        "join" => {
            let j = d.join_group(&unhex(arg(&args, 1)?)?).map_err(e)?;
            format!("{} {}", hex(&j.group_id), j.epoch)
        }
        "encrypt" => hex(&d
            .encrypt_message(&unhex(arg(&args, 1)?)?, &unhex(arg(&args, 2)?)?)
            .map_err(e)?),
        "process" => {
            match d
                .process_message(&unhex(arg(&args, 1)?)?, &unhex(arg(&args, 2)?)?)
                .map_err(e)?
            {
                ProcessedMessage::Application {
                    plaintext, sender, ..
                } => format!(
                    "application {} {} {}",
                    hex(&plaintext),
                    sender.user_id,
                    sender.device_id
                ),
                ProcessedMessage::CommitApplied {
                    new_epoch,
                    self_removed,
                    ..
                } => format!("commit {new_epoch} {}", u8::from(self_removed)),
                ProcessedMessage::OwnMessage => "own".into(),
                ProcessedMessage::StaleCommit { epoch } => format!("stale {epoch}"),
            }
        }
        "epoch" => d
            .group_epoch(&unhex(arg(&args, 1)?)?)
            .map_err(e)?
            .to_string(),
        "active" => u8::from(d.is_group_active(&unhex(arg(&args, 1)?)?).map_err(e)?).to_string(),
        other => return Err(format!("unknown command {other}")),
    })
}

fn main() {
    let mut device = None;
    let stdin = io::stdin();
    let mut out = io::stdout().lock();
    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        let reply = match run(&mut device, &line) {
            Ok(v) if v.is_empty() => "ok".to_owned(),
            Ok(v) => format!("ok {v}"),
            Err(msg) => format!("err {}", msg.replace('\n', " ")),
        };
        if writeln!(out, "{reply}").and_then(|()| out.flush()).is_err() {
            break;
        }
    }
}
