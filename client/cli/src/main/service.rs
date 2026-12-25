use clap::Subcommand;
use std::path::Path;

#[cfg(windows)]
#[path = "windows_service/manager.rs"]
mod windows;

#[derive(Debug, Subcommand)]
pub(crate) enum ServiceCommand {
    /// Start this device at boot (run as Administrator)
    Install {
        /// Copy the selected enrolled device identity into the administrator-only machine profile
        #[arg(long, required = true)]
        migrate_identity: bool,
    },
    /// Stop and remove the boot-time service, retaining the machine profile
    Uninstall,
    /// Show the Service Control Manager state
    Status {
        /// Use machine-readable output
        #[arg(long)]
        json: bool,
    },
}

/// Machine profiles cannot retain a user certificate file path. Allow a custom
/// Relay CA only in desktop mode; service mode needs a publicly trusted Relay
/// certificate.
#[cfg(any(windows, test))]
pub(crate) fn validate_machine_relay_ca(relay_ca_cert_path: Option<&str>) -> Result<(), String> {
    if relay_ca_cert_path.is_some() {
        return Err(
            "Windows 开机服务不接受配置中的 relay.ca_cert_path：机器级配置不保留用户证书文件路径。\
             桌面模式可通过该字段为 Relay 指定自定义 CA；开机服务模式需使用公网受信任的 Relay 证书。\
             需要自定义 Relay CA 文件（包括自签 Relay）时请继续使用桌面模式。"
                .to_string(),
        );
    }
    Ok(())
}

pub(crate) fn run(config: &Path, command: ServiceCommand) -> Result<(), String> {
    #[cfg(windows)]
    {
        windows::run(config, command)
    }
    #[cfg(not(windows))]
    {
        let _ = (config, command);
        Err("service 命令仅支持 Windows".to_string())
    }
}

#[cfg(test)]
mod tests {
    use crate::Cli;
    use clap::Parser;

    #[test]
    fn identity_migration_requires_explicit_consent() {
        assert!(Cli::try_parse_from(["p2wlan", "service", "install"]).is_err());
        assert!(
            Cli::try_parse_from(["p2wlan", "service", "install", "--migrate-identity"]).is_ok()
        );
    }

    #[test]
    fn machine_service_rejects_custom_relay_ca_path_with_desktop_guidance() {
        let error = super::validate_machine_relay_ca(Some("relay-ca.crt")).unwrap_err();
        assert!(error.contains("relay.ca_cert_path"), "{error}");
        assert!(error.contains("桌面模式"), "{error}");
        assert!(error.contains("公网受信任"), "{error}");
        assert!(super::validate_machine_relay_ca(None).is_ok());
    }
}
