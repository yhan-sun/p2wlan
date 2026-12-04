use clap::{Args, Parser, Subcommand};
use p2pnet_daemon::{Config, PathPolicy};
use reqwest::Url;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::env;
use std::ffi::OsString;
use std::fs::{self, File, OpenOptions};
#[cfg(unix)]
use std::io;
use std::io::{Read, Write};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

mod formatting;
use formatting::*;
mod support_redaction;
use support_redaction::redact_support_text;
#[path = "main/service.rs"]
mod service;

// A control server is an explicit user setting.  Keep the value empty so a
// fresh CLI cannot silently contact a project-owned deployment.
const DEFAULT_CONTROL_SERVER: &str = "";
const DEFAULT_NETWORK: &str = "default";
const DEFAULT_DIAGNOSTICS_BIND: &str = "127.0.0.1:39277";
const DEFAULT_UPDATE_REPO: &str = "yhan-sun/p2wlan";
const DEFAULT_INSTALL_DIR: &str = "/usr/local/bin";
const SUPPORTED_CONFIG_KEYS: &str = "control、network、device-name、interface、mtu、mtu-mode、mss-clamping、fec-mode、compression、qos、max-tx-mbps、relay-transport、business-padding-16、udp-bind、udp-advertise、stun、port-mapping/upnp、birthday-probing、socket-pool、disable-sym-hole-punching、lazy-p2p、max-punch-pps、max-punch-sockets、linear-scan-count、firewall-probe-addresses、diagnostics、resource-capture、relay、relay-regions、relay-selection-timeout、relay-policy、prefer-direct、path-policy、relay-startup-timeout、proxy-mode、wake-allow-remote、wake-proxy-interface";

#[derive(Parser, Debug)]
#[command(name = "p2wlan", version, about = "p2wlan command-line client")]
struct Cli {
    /// Use a custom daemon configuration file
    #[arg(long, global = true, value_name = "PATH")]
    config: Option<PathBuf>,

    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand, Debug)]
enum Commands {
    /// Log in to the control server and save the session
    Login(AuthArgs),
    /// Register or submit an application if approval is required
    Register(AuthArgs),
    /// Remove the saved control-server session
    Logout,
    /// Show the current account identity from the control server
    Account {
        #[command(subcommand)]
        command: AccountCommand,
    },
    /// Start the TUN daemon in the background
    #[command(alias = "start")]
    Up,
    /// Stop the running TUN daemon
    #[command(alias = "stop")]
    Down,
    /// Show daemon and peer status
    Status {
        /// Print the complete diagnostics response as JSON
        #[arg(long)]
        json: bool,
        /// Read the opt-in software buffer observation as JSON
        #[arg(long, conflicts_with = "json")]
        resources: bool,
    },
    /// Read daemon logs
    Logs {
        /// Number of recent lines to print
        #[arg(short = 'n', long, default_value_t = 100)]
        lines: usize,
        /// Continue following the log file
        #[arg(short = 'f', long)]
        follow: bool,
    },
    /// View or update persistent settings
    Config {
        #[command(subcommand)]
        command: ConfigCommand,
    },
    /// Verify or repair the daemon's live overlay route
    Route {
        #[command(subcommand)]
        command: RouteCommand,
    },
    /// Manage control-plane rooms and independent local room daemons
    Room {
        #[command(subcommand)]
        command: RoomCommand,
    },
    /// Manage Wake-on-LAN
    Wake {
        #[command(subcommand)]
        command: WakeCommand,
    },
    /// Collect a redacted, server-compatible diagnostic support bundle
    SupportBundle(SupportBundleArgs),
    /// Diagnose local config, daemon status, direct UDP, and relay fallback
    Doctor,
    /// Manage Windows boot-time service
    Service {
        #[command(subcommand)]
        command: service::ServiceCommand,
    },
    /// Download and install the latest Linux CLI release
    Update(UpdateArgs),
    /// Internal elevated launcher used by `p2wlan up`
    #[command(name = "__start-daemon", hide = true)]
    InternalStart(InternalStartArgs),
}

#[derive(Args, Debug)]
struct AuthArgs {
    /// Account email address or username
    #[arg(short = 'u', long = "username", alias = "email")]
    username: String,
    /// Account password. Omit this option to enter it without terminal echo.
    #[arg(short = 'p', long)]
    password: Option<String>,
    /// Control server URL
    #[arg(short = 's', long, value_name = "URL")]
    server: Option<String>,
}

#[derive(Subcommand, Debug)]
enum ConfigCommand {
    /// Show the effective configuration with secrets redacted
    Show,
    /// Print the configuration file path
    Path,
    /// Protect the private keys of an existing profile while its daemon is stopped
    ProtectIdentity {
        /// Absolute path to an externally managed 256-bit key (Unix)
        #[arg(
            long,
            value_name = "PATH",
            conflicts_with = "windows_dpapi",
            required_unless_present = "windows_dpapi"
        )]
        key_file: Option<PathBuf>,
        /// Use Windows DPAPI for the current user
        #[arg(long)]
        windows_dpapi: bool,
    },
    /// Set one supported configuration value
    Set {
        /// control, network, device-name, interface, mtu, mtu-mode, mss-clamping, fec-mode, compression, qos, max-tx-mbps, relay-transport, business-padding-16, udp-bind, udp-advertise, stun, port-mapping/upnp, birthday-probing, socket-pool, disable-sym-hole-punching, lazy-p2p, max-punch-pps, max-punch-sockets, linear-scan-count, firewall-probe-addresses, diagnostics, resource-capture, relay, relay-regions, relay-selection-timeout, relay-policy, prefer-direct, path-policy, relay-startup-timeout, proxy-mode, wake-allow-remote, or wake-proxy-interface
        key: String,
        value: String,
    },
}

#[derive(Subcommand, Debug)]
enum AccountCommand {
    /// Show username, email, user ID, and server without exposing tokens
    Show {
        #[arg(long)]
        json: bool,
    },
}

#[derive(Args, Debug)]
struct UpdateArgs {
    /// GitHub repository, for example yhan-sun/p2wlan
    #[arg(long, default_value = DEFAULT_UPDATE_REPO)]
    repo: String,
    /// Install a specific release tag instead of the latest release
    #[arg(long, value_name = "TAG")]
    version: Option<String>,
    /// Installation directory for p2wlan and p2wlan-daemon
    #[arg(long, value_name = "DIR")]
    install_dir: Option<PathBuf>,
    /// Only print what would be installed
    #[arg(long)]
    dry_run: bool,
}

#[derive(Args, Debug)]
struct InternalStartArgs {
    #[arg(long)]
    config: PathBuf,
    #[arg(long)]
    state_dir: PathBuf,
    #[arg(long)]
    daemon: PathBuf,
}

#[derive(Debug, Deserialize)]
struct AuthResponse {
    success: Option<bool>,
    token: Option<String>,
    error: Option<String>,
    status: Option<String>,
    application_id: Option<String>,
    approval_code: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
struct CliSessionRecord {
    server: String,
    token: String,
}

#[derive(Debug, Deserialize)]
struct GitHubRelease {
    tag_name: String,
    html_url: Option<String>,
    assets: Vec<GitHubAsset>,
}

#[derive(Debug, Deserialize)]
struct GitHubAsset {
    name: String,
    browser_download_url: String,
}

#[tokio::main]
async fn main() -> ExitCode {
    match run(Cli::parse()).await {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("错误：{error}");
            ExitCode::FAILURE
        }
    }
}

async fn run(cli: Cli) -> Result<(), String> {
    let config_path = cli.config.unwrap_or_else(default_config_path);
    match cli.command {
        Commands::Login(args) => authenticate(&config_path, args, false).await,
        Commands::Register(args) => authenticate(&config_path, args, true).await,
        Commands::Logout => logout(&config_path).await,
        Commands::Account { command } => account_command(&config_path, command).await,
        Commands::Up => start(&config_path).await,
        Commands::Down => stop(&config_path).await,
        Commands::Status { json, resources } => {
            if resources {
                resource_status(&config_path).await
            } else {
                status(&config_path, json).await
            }
        }
        Commands::Logs { lines, follow } => logs(&config_path, lines, follow),
        Commands::Config { command } => config_command(&config_path, command),
        Commands::Route { command } => route_command(&config_path, command).await,
        Commands::Room { command } => room_command(&config_path, command).await,
        Commands::Wake { command } => wake_command(&config_path, command).await,
        Commands::SupportBundle(args) => support_bundle(&config_path, args).await,
        Commands::Doctor => doctor(&config_path).await,
        Commands::Service { command } => service::run(&config_path, command),
        Commands::Update(args) => update(&config_path, args).await,
        Commands::InternalStart(args) => start_daemon_as_root(args).await,
    }
}

include!("main/auth.rs");
include!("main/daemon.rs");
include!("main/diagnostics.rs");
include!("main/update.rs");
include!("main/config.rs");
include!("main/paths.rs");
include!("main/openwrt.rs");
include!("main/routes.rs");
include!("main/rooms.rs");
include!("main/wake.rs");
include!("main/wake_control.rs");
include!("main/support.rs");

#[cfg(test)]
#[path = "main/tests.rs"]
mod tests;
