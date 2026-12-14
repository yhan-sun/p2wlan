//! Bounded, no-shell subprocess adapter. Every mutable operation uses a
//! per-owner identifier; delayed cleanup does not delete a replacement route.
use super::OsResult;
use std::{path::Path, process::Stdio, time::Duration};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

const MAX_OUTPUT: u64 = 256 * 1024;

#[derive(Debug)]
pub(super) enum Op<'a> {
    VerifyTun(&'a str),
    VerifyForwarding,
    Inventory,
    PolicyRules,
    Route {
        add: bool,
        prefix: &'a str,
        tun: &'a str,
        metric: u32,
    },
    Firewall(&'a str),
    Tables,
    Snapshot(&'a str),
}

pub(super) trait Runner: Send + 'static {
    async fn run(&mut self, command: Op<'_>) -> OsResult<String>;
}

pub(super) struct Host;

impl Runner for Host {
    async fn run(&mut self, command: Op<'_>) -> OsResult<String> {
        tokio::time::timeout(Duration::from_secs(2), execute(command))
            .await
            .map_err(|_| "subnet_command_timeout")?
    }
}

async fn execute(command: Op<'_>) -> OsResult<String> {
    match command {
        Op::VerifyTun(tun) => {
            let flags = tokio::fs::read_to_string(format!("/sys/class/net/{tun}/tun_flags"))
                .await
                .map_err(|_| "subnet_not_tun")?;
            if !matches!(u32::from_str_radix(flags.trim().trim_start_matches("0x"),16), Ok(v) if v & 3 == 1)
            {
                return Err("subnet_not_tun");
            }
            Ok(String::new())
        }
        Op::VerifyForwarding => {
            let enabled = tokio::fs::read_to_string("/proc/sys/net/ipv4/ip_forward")
                .await
                .map_err(|_| "subnet_forwarding_unavailable")?;
            if enabled.trim() != "1" {
                return Err("subnet_forwarding_disabled");
            }
            Ok(String::new())
        }
        Op::PolicyRules => run("ip", &["-4", "rule", "show"], None).await,
        Op::Inventory => run("ip", &["-4", "-o", "route", "show", "table", "all"], None).await,
        Op::Route {
            add,
            prefix,
            tun,
            metric,
        } => {
            run(
                "ip",
                &[
                    "-4",
                    "route",
                    if add { "add" } else { "del" },
                    prefix,
                    "dev",
                    tun,
                    "proto",
                    "static",
                    "metric",
                    &metric.to_string(),
                ],
                None,
            )
            .await
        }
        Op::Firewall(script) => run("nft", &["-f", "-"], Some(script)).await,
        Op::Tables => run("nft", &["-n", "list", "tables", "ip"], None).await,
        Op::Snapshot(name) => run("nft", &["-n", "list", "table", "ip", name], None).await,
    }
}

async fn run(program: &str, args: &[&str], input: Option<&str>) -> OsResult<String> {
    let binary = ["/usr/sbin", "/sbin", "/usr/bin", "/bin"]
        .into_iter()
        .map(|base| Path::new(base).join(program))
        .find(|p| p.is_file())
        .ok_or("subnet_tool_missing")?;
    let mut child = tokio::process::Command::new(binary)
        .env_clear()
        .args(args)
        .kill_on_drop(true)
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stderr(Stdio::null())
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|_| "subnet_command_spawn")?;
    if let Some(script) = input {
        let mut stdin = child.stdin.take().ok_or("subnet_command_stdin")?;
        stdin
            .write_all(script.as_bytes())
            .await
            .map_err(|_| "subnet_command_stdin")?;
    }
    let mut output = String::new();
    let bytes = child
        .stdout
        .take()
        .ok_or("subnet_command_stdout")?
        .take(MAX_OUTPUT + 1)
        .read_to_string(&mut output)
        .await
        .map_err(|_| "subnet_command_stdout")?;
    if bytes as u64 > MAX_OUTPUT {
        return Err("subnet_inventory_too_large");
    }
    let status = child.wait().await.map_err(|_| "subnet_command_wait")?;
    if !status.success() {
        return Err(if program == "ip" {
            "subnet_ip_failed"
        } else {
            "subnet_nft_failed"
        });
    }
    Ok(output)
}
