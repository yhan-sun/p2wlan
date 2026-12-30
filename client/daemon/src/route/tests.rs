// ============================================================
// Tests
// ============================================================

#[cfg(test)]
#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
mod tests {
    use super::*;
    use std::sync::Arc;

    /// A mock runner that simulates route table state.
    #[derive(Debug, Default)]
    struct MockRunner {
        preexisting: Mutex<Vec<String>>,
        /// Routes present on an unexpected interface (simulates a third-party
        /// or stale route the daemon does not own).
        conflicting: Arc<Mutex<Vec<String>>>,
        owned_added: Mutex<Vec<String>>,
        add_fail: Mutex<Vec<String>>,
        show_fail: Arc<Mutex<bool>>,
        del_fail: Arc<Mutex<bool>>,
        delete_calls: Arc<Mutex<Vec<String>>>,
        last_show: Mutex<Option<String>>,
    }

    impl MockRunner {
        fn with_preexisting(cidr: &str) -> Self {
            Self {
                preexisting: Mutex::new(vec![cidr.to_string()]),
                ..Default::default()
            }
        }
        fn with_add_fail(cidr: &str) -> Self {
            Self {
                add_fail: Mutex::new(vec![cidr.to_string()]),
                ..Default::default()
            }
        }
        fn with_conflict(cidr: &str) -> Self {
            Self {
                conflicting: Arc::new(Mutex::new(vec![cidr.to_string()])),
                ..Default::default()
            }
        }
        fn route_line(&self, cidr: &str) -> Option<String> {
            // A conflicting entry wins over ownership: it simulates an external
            // actor having moved/replaced the route after we added it.
            if self.conflicting.lock().unwrap().iter().any(|p| p == cidr) {
                Some(format!("{cidr} dev p2pnet1 scope link"))
            } else if self.owned_added.lock().unwrap().iter().any(|p| p == cidr)
                || self.preexisting.lock().unwrap().iter().any(|p| p == cidr)
            {
                Some(format!("{cidr} dev p2pnet0 scope link"))
            } else {
                None
            }
        }
    }

    impl RouteCommandRunner for MockRunner {
        fn route_show(&self, cidr: &str) -> Result<String, crate::DaemonError> {
            if *self.show_fail.lock().unwrap() {
                return Err(crate::DaemonError::Network("route query failed".into()));
            }
            let mut last = self.last_show.lock().unwrap();
            *last = Some(cidr.to_string());
            Ok(self.route_line(cidr).unwrap_or_default())
        }

        fn route_add(&self, cidr: &str, _interface: &str) -> Result<bool, crate::DaemonError> {
            if self.add_fail.lock().unwrap().iter().any(|f| f == cidr) {
                Ok(false)
            } else if self.route_line(cidr).is_some() {
                // A conflicting pre-existing route makes the real `ip route add`
                // fail; simulate that so the daemon never silently takes over a
                // route it does not own.
                Ok(false)
            } else {
                self.owned_added.lock().unwrap().push(cidr.to_string());
                Ok(true)
            }
        }

        fn route_del(&self, cidr: &str, _interface: &str) -> Result<bool, crate::DaemonError> {
            self.delete_calls.lock().unwrap().push(cidr.to_string());
            if *self.del_fail.lock().unwrap() {
                return Ok(false);
            }
            self.owned_added.lock().unwrap().retain(|o| o != cidr);
            Ok(true)
        }
    }

    #[test]
    fn test_add_new_route_records_ownership() {
        let runner = Box::new(MockRunner::default());
        let rm = RouteManager::new_with_runner("p2pnet0".into(), runner);

        rm.add_cidr_route("10.20.0.0/16").unwrap();

        let added = rm.routes_added.lock().unwrap();
        assert_eq!(added.len(), 1, "new route should be recorded as owned");
    }

    #[test]
    fn test_preexisting_route_not_recorded() {
        let runner = Box::new(MockRunner::with_preexisting("10.20.0.0/16"));
        let rm = RouteManager::new_with_runner("p2pnet0".into(), runner);

        rm.add_cidr_route("10.20.0.0/16").unwrap();

        let added = rm.routes_added.lock().unwrap();
        assert_eq!(
            added.len(),
            0,
            "pre-existing route on same interface must not be recorded as owned"
        );
    }

    #[test]
    fn test_conflicting_route_on_different_interface_errors() {
        let runner = Box::new(MockRunner::with_preexisting("10.20.0.0/16"));
        // Same preexisting entry but MockRunner always reports dev p2pnet0,
        // so to test conflict we need a different interface RouteManager.
        let rm = RouteManager::new_with_runner("p2pnet1".into(), runner);

        let result = rm.add_cidr_route("10.20.0.0/16");
        assert!(result.is_err(), "conflicting route should return error");
        let err = result.unwrap_err().to_string();
        assert!(err.contains("conflict"), "error should mention conflict");
    }

    #[test]
    fn interface_prefix_is_not_an_exact_match() {
        let cidr = "10.20.0.0/16";
        let runner = MockRunner::with_conflict(cidr);
        let rm = RouteManager::new_with_runner("p2pnet".into(), Box::new(runner));

        assert!(rm.add_cidr_route(cidr).is_err());
        assert_eq!(rm.describe_overlay_route(cidr).state, RouteState::Conflict);
        assert!(rm.owned_routes().is_empty());
    }

    #[test]
    fn route_parser_rejects_non_direct_or_ambiguous_outputs() {
        assert_eq!(linux_route_state("10.20.0.0/16", ""), LinuxRoute::Missing);
        assert_eq!(
            linux_route_state(
                "10.20.0.0/16",
                "unicast 10.20.0.0/16 dev p2pnet0 proto kernel scope link"
            ),
            LinuxRoute::Direct("p2pnet0")
        );
        for line in [
            "blackhole 10.20.0.0/16",
            "10.20.2.0/24 dev p2pnet0",
            "10.20.0.0/16 via 10.0.0.1 dev p2pnet0",
            "10.20.0.0/16 nhid 1 dev p2pnet0",
            "10.20.0.0/16 dev",
            "10.20.0.0/16 dev p2pnet0 dev other0",
            "10.20.0.0/16 dev p2pnet0\n10.20.0.0/16 dev other0",
        ] {
            assert_eq!(
                linux_route_state("10.20.0.0/16", line),
                LinuxRoute::Other,
                "{line}"
            );
        }
    }

    #[test]
    fn failed_query_or_delete_preserves_ownership_for_retry() {
        let cidr = "10.20.0.0/16";
        let runner = MockRunner::default();
        let show_fail = Arc::clone(&runner.show_fail);
        let del_fail = Arc::clone(&runner.del_fail);
        let calls = Arc::clone(&runner.delete_calls);
        let rm = RouteManager::new_with_runner("p2pnet0".into(), Box::new(runner));
        rm.add_cidr_route(cidr).unwrap();

        *show_fail.lock().unwrap() = true;
        assert_eq!(rm.describe_overlay_route(cidr).state, RouteState::Unknown);
        rm.cleanup();
        assert_eq!(rm.owned_routes().len(), 1);
        assert!(calls.lock().unwrap().is_empty());

        *show_fail.lock().unwrap() = false;
        *del_fail.lock().unwrap() = true;
        rm.cleanup();
        assert_eq!(rm.owned_routes().len(), 1);

        *del_fail.lock().unwrap() = false;
        rm.cleanup();
        assert!(rm.owned_routes().is_empty());
        assert_eq!(calls.lock().unwrap().len(), 2);
    }

    #[test]
    fn test_cleanup_only_removes_owned_routes() {
        let runner = Box::new(MockRunner::default());
        let rm = RouteManager::new_with_runner("p2pnet0".into(), runner);

        rm.add_cidr_route("10.20.0.0/16").unwrap();
        rm.add_cidr_route("192.168.0.0/24").unwrap();

        rm.cleanup();

        let added = rm.routes_added.lock().unwrap();
        assert!(added.is_empty(), "cleanup should clear all owned routes");
    }

    #[test]
    fn test_add_failure_not_recorded() {
        let runner = Box::new(MockRunner::with_add_fail("10.20.0.0/16"));
        let rm = RouteManager::new_with_runner("p2pnet0".into(), runner);

        let result = rm.add_cidr_route("10.20.0.0/16");
        assert!(result.is_err(), "add failure should propagate");

        let added = rm.routes_added.lock().unwrap();
        assert_eq!(
            added.len(),
            0,
            "failed route add must not be recorded as owned"
        );
    }

    #[test]
    fn test_repair_never_deletes_third_party_conflicting_route() {
        // A conflicting route the daemon does not own must survive repair:
        // repair may only remove routes this process actually added.
        let runner = Box::new(MockRunner::with_conflict("10.20.0.0/16"));
        let rm = RouteManager::new_with_runner("p2pnet0".into(), runner);

        let before = rm.describe_overlay_route("10.20.0.0/16");
        assert_eq!(before.state, RouteState::Conflict);
        assert_eq!(before.actual_interface.as_deref(), Some("p2pnet1"));
        assert!(!before.owned, "a third-party route is never owned by us");

        let after = rm.repair_overlay_route("10.20.0.0/16");

        assert_eq!(
            after.state,
            RouteState::Conflict,
            "a third-party conflict cannot be silently 'fixed'"
        );
        assert_eq!(
            after.actual_interface.as_deref(),
            Some("p2pnet1"),
            "the third-party route must still be present on its own interface"
        );
        assert_eq!(rm.owned_routes().len(), 0, "we must not claim ownership");
    }

    #[test]
    fn test_repair_does_not_delete_an_externally_moved_route() {
        // An external replacement is no longer ours, even if its CIDR matches.
        let runner = Box::new(MockRunner::default());
        let conflicting = Arc::clone(&runner.conflicting);
        let delete_calls = Arc::clone(&runner.delete_calls);
        let rm = RouteManager::new_with_runner("p2pnet0".into(), runner);

        // We own it on p2pnet0 first.
        rm.add_cidr_route("10.20.0.0/16").unwrap();
        assert_eq!(rm.owned_routes().len(), 1);

        // External actor moves it to p2pnet1 (simulate conflict, still owned).
        conflicting.lock().unwrap().push("10.20.0.0/16".to_string());

        let before = rm.describe_overlay_route("10.20.0.0/16");
        assert_eq!(before.state, RouteState::Conflict);
        assert!(before.owned);

        let after = rm.repair_overlay_route("10.20.0.0/16");
        assert_eq!(after.state, RouteState::Conflict);
        assert_eq!(rm.owned_routes().len(), 0);
        assert!(delete_calls.lock().unwrap().is_empty());
    }

    #[test]
    fn test_repair_missing_route_becomes_installed() {
        let runner = Box::new(MockRunner::default());
        let rm = RouteManager::new_with_runner("p2pnet0".into(), runner);

        let before = rm.describe_overlay_route("10.20.0.0/16");
        assert_eq!(before.state, RouteState::Missing);

        let after = rm.repair_overlay_route("10.20.0.0/16");
        assert_eq!(after.state, RouteState::Installed);
        assert_eq!(after.actual_interface.as_deref(), Some("p2pnet0"));
        assert!(after.owned);
    }
}

#[cfg(test)]
mod windows_helper_tests {
    use super::*;

    #[test]
    fn detects_managed_windows_interface_aliases() {
        assert!(windows_is_managed_interface_alias("p2wlan"));
        assert!(windows_is_managed_interface_alias("P2WLAN-test"));
        assert!(windows_is_managed_interface_alias("p2pnet0"));
        assert!(windows_is_managed_interface_alias("p2r-room1"));
        assert!(!windows_is_managed_interface_alias("Ethernet"));
        assert!(!windows_is_managed_interface_alias("Wi-Fi"));
    }

    #[test]
    fn detects_windows_route_duplicate_errors() {
        assert!(windows_route_already_exists_message(
            "",
            "New-NetRoute : Instance MSFT_NetRoute already exists"
        ));
        assert!(windows_route_already_exists_message(
            "",
            "FullyQualifiedErrorId : Windows System Error 87,New-NetRoute\nMSFT_NetRoute"
        ));
        assert!(windows_route_already_exists_message("", "对象已存在。"));
        assert!(windows_route_already_exists_message("", "路由已存在。"));
        assert!(!windows_route_already_exists_message(
            "",
            "New-NetRoute : Access is denied"
        ));
    }

    #[test]
    fn detects_netsh_route_output_for_interface() {
        let output = "\
Publish  Type      Met  Prefix          Idx  Gateway/Interface Name
-------  --------  ---  --------------  ---  ----------------------
No       Manual    256  10.20.0.0/16     42  p2wlan
No       Manual    256  10.21.0.0/16     43  Ethernet";

        assert!(windows_netsh_route_output_has_interface(
            output,
            "10.20.0.0/16",
            "P2WLAN"
        ));
        assert!(!windows_netsh_route_output_has_interface(
            output,
            "10.21.0.0/16",
            "p2wlan"
        ));
    }

    #[test]
    fn parses_ipv4_destination_prefix_and_rejects_ipv6_or_malformed() {
        assert_eq!(
            windows_parse_ipv4_destination_prefix(" 10.21.1.0/24 ").unwrap(),
            (Ipv4Addr::new(10, 21, 1, 0), 24)
        );
        assert_eq!(
            windows_parse_ipv4_destination_prefix("0.0.0.0/0").unwrap(),
            (Ipv4Addr::UNSPECIFIED, 0)
        );
        assert!(windows_parse_ipv4_destination_prefix("10.21.1.0/33").is_err());
        assert!(windows_parse_ipv4_destination_prefix("::/0").is_err());
        assert!(windows_parse_ipv4_destination_prefix("not-a-cidr").is_err());
    }

    #[test]
    fn selects_all_matching_ipv4_interfaces_without_misreading_ipv6_or_defaults() {
        let overlay = Ipv4Addr::new(10, 21, 1, 0);
        let rows = vec![
            WindowsRouteRow {
                family: WINDOWS_AF_INET,
                prefix_len: 24,
                destination: overlay,
                interface_luid: 0x1040,
                interface_index: 64,
            },
            WindowsRouteRow {
                family: WINDOWS_AF_INET,
                prefix_len: 24,
                destination: overlay,
                interface_luid: 0x1040,
                interface_index: 64,
            },
            WindowsRouteRow {
                family: WINDOWS_AF_INET,
                prefix_len: 24,
                destination: overlay,
                interface_luid: 0x1041,
                interface_index: 65,
            },
            WindowsRouteRow {
                family: WINDOWS_AF_INET,
                prefix_len: 16,
                destination: Ipv4Addr::new(10, 21, 0, 0),
                interface_luid: 0x1042,
                interface_index: 66,
            },
            WindowsRouteRow {
                family: WINDOWS_AF_INET,
                prefix_len: 24,
                destination: Ipv4Addr::new(10, 21, 2, 0),
                interface_luid: 0x1043,
                interface_index: 67,
            },
            WindowsRouteRow {
                family: 23,
                prefix_len: 24,
                destination: overlay,
                interface_luid: 0x1044,
                interface_index: 68,
            },
            WindowsRouteRow {
                family: WINDOWS_AF_INET,
                prefix_len: 0,
                destination: Ipv4Addr::UNSPECIFIED,
                interface_luid: 0x1046,
                interface_index: 70,
            },
        ];
        assert_eq!(
            windows_collect_route_interfaces(&rows, overlay, 24),
            vec![
                WindowsRouteInterface {
                    interface_luid: 0x1040,
                    interface_index: 64,
                },
                WindowsRouteInterface {
                    interface_luid: 0x1041,
                    interface_index: 65,
                },
            ]
        );
        assert_eq!(
            windows_collect_route_interfaces(&rows, Ipv4Addr::UNSPECIFIED, 0),
            vec![WindowsRouteInterface {
                interface_luid: 0x1046,
                interface_index: 70,
            }]
        );
        assert_eq!(
            windows_collect_route_interfaces(&[], overlay, 24),
            Vec::<WindowsRouteInterface>::new()
        );
    }

    #[test]
    fn default_route_multi_nic_keeps_every_matching_interface() {
        let rows = vec![
            WindowsRouteRow {
                family: WINDOWS_AF_INET,
                prefix_len: 0,
                destination: Ipv4Addr::UNSPECIFIED,
                interface_luid: 0x1012,
                interface_index: 12,
            },
            WindowsRouteRow {
                family: WINDOWS_AF_INET,
                prefix_len: 0,
                destination: Ipv4Addr::UNSPECIFIED,
                interface_luid: 0x1013,
                interface_index: 13,
            },
            WindowsRouteRow {
                family: WINDOWS_AF_INET,
                prefix_len: 0,
                destination: Ipv4Addr::UNSPECIFIED,
                interface_luid: 0x1012,
                interface_index: 12,
            },
        ];
        assert_eq!(
            windows_collect_route_interfaces(&rows, Ipv4Addr::UNSPECIFIED, 0),
            vec![
                WindowsRouteInterface {
                    interface_luid: 0x1012,
                    interface_index: 12,
                },
                WindowsRouteInterface {
                    interface_luid: 0x1013,
                    interface_index: 13,
                },
            ]
        );
    }

    #[test]
    fn resolves_aliases_deduplicated_and_fails_on_any_alias_error_for_fallback() {
        let interfaces = [
            WindowsRouteInterface {
                interface_luid: 0x1040,
                interface_index: 64,
            },
            WindowsRouteInterface {
                interface_luid: 0x1041,
                interface_index: 65,
            },
            WindowsRouteInterface {
                interface_luid: 0x1042,
                interface_index: 66,
            },
        ];
        let aliases = windows_resolve_route_aliases(&interfaces, |interface| {
            match interface.interface_index {
                64 => Ok((
                    interface.interface_luid,
                    interface.interface_index,
                    "Ethernet".to_string(),
                )),
                65 => Ok((
                    interface.interface_luid,
                    interface.interface_index,
                    "p2wlan".to_string(),
                )),
                66 => Ok((
                    interface.interface_luid,
                    interface.interface_index,
                    "ethernet".to_string(),
                )),
                other => panic!("unexpected interface index {other}"),
            }
        })
        .unwrap();
        assert_eq!(aliases, vec!["Ethernet", "p2wlan"]);

        let error = windows_resolve_route_aliases(&interfaces[..2], |interface| {
            match interface.interface_index {
                64 => Ok((
                    interface.interface_luid,
                    interface.interface_index,
                    "Ethernet".to_string(),
                )),
                65 => Err(crate::DaemonError::Network(
                    "GetIfEntry2 failed: status=5".to_string(),
                )),
                other => panic!("unexpected interface index {other}"),
            }
        })
        .unwrap_err();
        assert!(error.to_string().contains("GetIfEntry2"));

        let empty = windows_resolve_route_aliases(&interfaces[..1], |interface| {
            Ok((
                interface.interface_luid,
                interface.interface_index,
                "   ".to_string(),
            ))
        })
        .unwrap_err();
        assert!(empty.to_string().contains("alias"));
    }

    #[test]
    fn rejects_reused_interface_index_when_route_luid_differs() {
        let route_interface = WindowsRouteInterface {
            interface_luid: 0x1111,
            interface_index: 64,
        };
        let error = windows_resolve_route_aliases(&[route_interface], |_| {
            // The interface was deleted and recreated after the route table
            // snapshot, so index 64 now belongs to a different LUID.
            Ok((0x2222, 64, "p2wlan".to_string()))
        })
        .unwrap_err();
        assert!(
            error.to_string().contains("interface identity"),
            "unexpected error: {error}"
        );

        let mismatched_index = windows_resolve_route_aliases(&[route_interface], |expected| {
            Ok((
                expected.interface_luid,
                expected.interface_index + 1,
                "Ethernet".to_string(),
            ))
        })
        .unwrap_err();
        assert!(
            mismatched_index.to_string().contains("interface identity"),
            "unexpected error: {mismatched_index}"
        );

        let zero_luid = windows_resolve_route_aliases(
            &[WindowsRouteInterface {
                interface_luid: 0,
                interface_index: 64,
            }],
            |_| Ok((0, 64, "Ethernet".to_string())),
        )
        .unwrap_err();
        assert!(
            zero_luid.to_string().contains("interface identity"),
            "unexpected error: {zero_luid}"
        );

        let aliases = windows_resolve_route_aliases(&[route_interface], |expected| {
            Ok((
                expected.interface_luid,
                expected.interface_index,
                "Ethernet".to_string(),
            ))
        })
        .unwrap();
        assert_eq!(aliases, vec!["Ethernet"]);
    }

    #[test]
    fn route_query_prefers_native_and_skips_fallback_for_no_route() {
        let fallback_called = std::cell::Cell::new(false);
        let aliases = windows_query_route_aliases_with_fallback(
            "10.21.1.0/24",
            |network, prefix_len| {
                assert_eq!(network, Ipv4Addr::new(10, 21, 1, 0));
                assert_eq!(prefix_len, 24);
                Ok(vec!["p2wlan".to_string(), "Ethernet".to_string()])
            },
            |_| {
                fallback_called.set(true);
                panic!("fallback must not run when native succeeds");
            },
        )
        .unwrap();
        assert_eq!(aliases, vec!["p2wlan", "Ethernet"]);
        assert!(!fallback_called.get());

        let empty = windows_query_route_aliases_with_fallback(
            "10.21.2.0/24",
            |_, _| Ok(Vec::new()),
            |_| {
                fallback_called.set(true);
                panic!("empty native route table must mean Missing, not fallback");
            },
        )
        .unwrap();
        assert!(empty.is_empty());
        assert!(!fallback_called.get());
    }

    #[test]
    fn route_query_falls_back_on_native_error_and_propagates_double_failure() {
        let fallback_called = std::cell::Cell::new(false);
        let aliases = windows_query_route_aliases_with_fallback(
            "10.21.1.0/24",
            |_, _| {
                Err(crate::DaemonError::Network(
                    "GetIpForwardTable2 failed: status=5".to_string(),
                ))
            },
            |prefix| {
                fallback_called.set(true);
                assert_eq!(prefix, "10.21.1.0/24");
                Ok(vec!["Ethernet".to_string()])
            },
        )
        .unwrap();
        assert_eq!(aliases, vec!["Ethernet"]);
        assert!(fallback_called.get());

        let error = windows_query_route_aliases_with_fallback(
            "10.21.1.0/24",
            |_, _| {
                Err(crate::DaemonError::Network(
                    "GetIpForwardTable2 failed: status=5".to_string(),
                ))
            },
            |_| {
                Err(crate::DaemonError::Network(
                    "Get-NetRoute failed: access denied".to_string(),
                ))
            },
        )
        .unwrap_err();
        assert!(error.to_string().contains("access denied"));
    }

    #[test]
    fn route_query_rejects_invalid_ipv6_without_calling_either_query() {
        let native_called = std::cell::Cell::new(false);
        let fallback_called = std::cell::Cell::new(false);
        let result = windows_query_route_aliases_with_fallback(
            "2001:db8::/64",
            |_, _| {
                native_called.set(true);
                Ok(Vec::new())
            },
            |_| {
                fallback_called.set(true);
                Ok(Vec::new())
            },
        );
        assert!(result.is_err());
        assert!(!native_called.get());
        assert!(!fallback_called.get());
    }
}
