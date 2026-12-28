use serde_json::Value;
use std::num::NonZeroU32;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct EffectiveTransport {
    fec: FecMode,
    compression: CompressionMode,
    qos: bool,
    max_tx_mbps: Option<u32>,
}

fn contract_fixture() -> Value {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../contracts/fixtures/desktop_transport_launch.json");
    let raw = std::fs::read_to_string(&path)
        .unwrap_or_else(|error| panic!("failed to read shared contract fixture {path:?}: {error}"));
    serde_json::from_str(&raw).expect("desktop_transport_launch.json must be valid JSON")
}

fn parse_fec(value: &Value) -> FecMode {
    serde_json::from_value(value.clone()).expect("fixture fec must be a FecMode")
}

fn parse_compression(value: &Value) -> CompressionMode {
    serde_json::from_value(value.clone()).expect("fixture compression must be a CompressionMode")
}

fn fixture_max_tx(value: &Value) -> Option<u32> {
    match value {
        Value::Null => None,
        Value::Number(number) => {
            let parsed = number.as_u64().expect("max_tx_mbps must be an integer") as u32;
            assert!(parsed > 0, "fixture max_tx_mbps must be positive");
            Some(parsed)
        }
        other => panic!("unexpected max_tx_mbps fixture value: {other:?}"),
    }
}

fn expected_transport(value: &Value) -> EffectiveTransport {
    EffectiveTransport {
        fec: parse_fec(&value["fec"]),
        compression: parse_compression(&value["compression"]),
        qos: value["qos"].as_bool().expect("fixture qos must be a bool"),
        max_tx_mbps: fixture_max_tx(&value["max_tx_mbps"]),
    }
}

fn effective(config: &Config) -> EffectiveTransport {
    EffectiveTransport {
        fec: config.transport.fec_mode,
        compression: config.transport.compression,
        qos: config.transport.enable_qos,
        max_tx_mbps: config.transport.max_tx_mbps.map(NonZeroU32::get),
    }
}

fn args_from(value: &Value) -> Vec<String> {
    value
        .as_array()
        .expect("fixture args must be an array")
        .iter()
        .map(|arg| {
            arg.as_str()
                .expect("fixture args must contain strings")
                .to_string()
        })
        .collect()
}

fn cli_from(args: &[String]) -> Result<Cli, clap::Error> {
    let mut argv = vec!["p2wlan-daemon".to_string()];
    argv.extend(args.iter().cloned());
    Cli::try_parse_from(argv)
}

fn config_with_profile(profile: &Value) -> Config {
    let mut config = Config::generate_default("https://control.example.com", "ui17-contract")
        .expect("synthetic config");
    config.transport.fec_mode = parse_fec(&profile["fec"]);
    config.transport.compression = parse_compression(&profile["compression"]);
    config.transport.enable_qos = profile["qos"].as_bool().expect("profile qos bool");
    config.transport.max_tx_mbps = fixture_max_tx(&profile["max_tx_mbps"])
        .map(|value| NonZeroU32::new(value).expect("positive fitted fixture max_tx_mbps"));
    config
}

fn case<'a>(fixture: &'a Value, name: &str) -> &'a Value {
    fixture["cases"]
        .as_array()
        .expect("fixture cases")
        .iter()
        .find(|case| case["name"].as_str() == Some(name))
        .unwrap_or_else(|| panic!("missing shared contract case {name}"))
}

#[test]
fn shared_desktop_transport_args_produce_expected_effective_values_and_persist_profile() {
    let fixture = contract_fixture();
    let cases = fixture["cases"].as_array().expect("fixture cases");
    assert!(
        cases.len() >= 10,
        "contract matrix must cover all required modes"
    );
    let tempdir = tempfile::tempdir().expect("synthetic tempdir");

    let generated = Config::generate_default("https://control.example.com", "ui17-default")
        .expect("synthetic generated config");
    assert_eq!(
        effective(&generated),
        expected_transport(&fixture["generated_default"]),
        "daemon generated defaults must match the shared contract"
    );
    let generated_path = tempdir.path().join("generated-default.json");
    generated.save_to_file(&generated_path).unwrap();
    assert_eq!(
        effective(&Config::load_from_file(&generated_path).unwrap()),
        expected_transport(&fixture["generated_default"])
    );

    for test_case in cases {
        let name = test_case["name"].as_str().expect("case name");
        let args = args_from(&test_case["args"]);
        assert!(
            !args
                .iter()
                .any(|arg| arg.contains("max-tx") || arg.contains("max_tx")),
            "{name}: Flutter CLI arguments must never carry profile max_tx_mbps: {args:?}"
        );

        let profile = &test_case["profile"];
        let mut runtime = config_with_profile(profile);
        let original = effective(&runtime);
        assert_eq!(
            original,
            expected_transport(profile),
            "{name}: synthetic profile baseline mismatch"
        );
        let expected = expected_transport(&test_case["effective"]);

        let cli = cli_from(&args).unwrap_or_else(|error| {
            panic!(
                "{name}: Flutter-generated arguments {args:?} were rejected by Rust clap: {error}"
            )
        });
        apply_cli_overrides(&mut runtime, &cli);
        apply_runtime_transport_overrides(&mut runtime, &cli);
        assert_eq!(
            effective(&runtime),
            expected,
            "{name}: effective values differ for Flutter args {args:?}"
        );

        // Saving during runtime re-registration must persist the original
        // profile FEC/compression/QoS and preserve max_tx_mbps.
        let path = tempdir.path().join(format!("{name}.json"));
        runtime.save_to_file(&path).unwrap();
        assert_eq!(
            effective(&runtime),
            expected,
            "{name}: save_to_file must not mutate the in-memory runtime override"
        );
        let saved = Config::load_from_file(&path).unwrap();
        assert_eq!(
            effective(&saved),
            original,
            "{name}: saved profile must retain original transport preferences"
        );
        let raw: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert!(
            raw.get("runtime_transport_original").is_none(),
            "{name}: hidden runtime snapshot must not be serialized"
        );
        assert_eq!(
            raw["transport"]["max_tx_mbps"], profile["max_tx_mbps"],
            "{name}: max_tx_mbps must survive runtime overrides and persistence"
        );
    }

    // Explicit spot checks keep the contract readable even if the fixture is
    // edited accidentally.
    let all_inherit = case(&fixture, "all_inherit_preserves_profile_and_rate_limit");
    assert!(args_from(&all_inherit["args"]).is_empty());
    let auto_true = case(&fixture, "explicit_auto_all_with_qos_true_preserves_limit");
    assert_eq!(
        args_from(&auto_true["args"]),
        vec![
            "--fec-mode",
            "auto",
            "--compression",
            "auto",
            "--qos",
            "true"
        ]
    );
    let off_false = case(&fixture, "explicit_off_all_with_qos_false_preserves_limit");
    assert_eq!(
        args_from(&off_false["args"]),
        vec![
            "--fec-mode",
            "off",
            "--compression",
            "off",
            "--qos",
            "false"
        ]
    );
}

#[test]
fn legacy_and_partial_profiles_migrate_and_keep_limit_across_runtime_save() {
    let fixture = contract_fixture();
    let migrations = fixture["migrations"].as_array().expect("migrations");
    assert!(migrations.len() >= 3);
    let tempdir = tempfile::tempdir().expect("synthetic tempdir");

    for migration in migrations {
        let name = migration["name"].as_str().expect("migration name");
        let path = tempdir.path().join(format!("migration-{name}.json"));
        std::fs::write(
            &path,
            serde_json::to_string_pretty(&migration["config"]).unwrap(),
        )
        .unwrap();
        let loaded = Config::load_from_file(&path)
            .unwrap_or_else(|error| panic!("{name}: legacy profile failed to load: {error}"));
        let expected = expected_transport(&migration["expected"]);
        assert_eq!(
            effective(&loaded),
            expected,
            "{name}: migrated defaults mismatch"
        );

        let saved_path = tempdir.path().join(format!("migration-saved-{name}.json"));
        loaded.save_to_file(&saved_path).unwrap();
        assert_eq!(
            effective(&Config::load_from_file(&saved_path).unwrap()),
            expected,
            "{name}: saved migration profile changed"
        );
    }

    // A legacy profile without [transport] accepts a Flutter single-field
    // runtime override without clobbering defaults or leaking that override
    // into the profile when saved during registration.
    let legacy = migrations
        .iter()
        .find(|migration| {
            migration["name"].as_str() == Some("legacy_profile_without_transport_section")
        })
        .expect("legacy migration fixture");
    let legacy_path = tempdir.path().join("legacy-runtime.json");
    std::fs::write(
        &legacy_path,
        serde_json::to_string_pretty(&legacy["config"]).unwrap(),
    )
    .unwrap();
    let mut legacy_config = Config::load_from_file(&legacy_path).unwrap();
    let args = args_from(
        &case(
            &fixture,
            "single_fec_off_preserves_other_profile_values_and_limit",
        )["args"],
    );
    let cli = cli_from(&args).unwrap();
    apply_cli_overrides(&mut legacy_config, &cli);
    apply_runtime_transport_overrides(&mut legacy_config, &cli);
    let mut expected_runtime = expected_transport(&legacy["expected"]);
    expected_runtime.fec = FecMode::Off;
    assert_eq!(effective(&legacy_config), expected_runtime);
    let saved_path = tempdir.path().join("legacy-runtime-saved.json");
    legacy_config.save_to_file(&saved_path).unwrap();
    assert_eq!(
        effective(&Config::load_from_file(&saved_path).unwrap()),
        expected_transport(&legacy["expected"]),
        "runtime override must not migrate into the legacy profile file"
    );
}

#[test]
fn invalid_cli_values_are_rejected_and_retry_with_valid_args_applies() {
    let fixture = contract_fixture();
    let invalid = fixture["invalid_args"].as_array().expect("invalid_args");
    assert!(invalid.len() >= 5);
    for args_value in invalid {
        let args = args_from(args_value);
        assert!(
            cli_from(&args).is_err(),
            "Rust clap unexpectedly accepted invalid transport args {args:?}"
        );
    }

    let retry = &fixture["retry"];
    let mut config = config_with_profile(&retry["profile"]);
    let original = effective(&config);
    let invalid_args = args_from(&retry["invalid_args"]);
    assert!(cli_from(&invalid_args).is_err());
    assert_eq!(
        effective(&config),
        original,
        "failed parse must not mutate the profile"
    );
    let valid_args = args_from(&retry["valid_args"]);
    let valid_cli = cli_from(&valid_args).expect("retry args must parse");
    apply_cli_overrides(&mut config, &valid_cli);
    apply_runtime_transport_overrides(&mut config, &valid_cli);
    assert_eq!(effective(&config), expected_transport(&retry["effective"]));
    assert_eq!(
        config.transport.max_tx_mbps.map(NonZeroU32::get),
        Some(40),
        "retry must preserve the existing rate limit"
    );
}
