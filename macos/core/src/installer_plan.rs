//! Pure-Rust planning, version verification, and safe uninstall rules for the
//! single-entry macOS installer (`Install MISAKA Scan.app`).
//!
//! Strictly separates `PublicSourceOnly` (no Epson binaries) from
//! `PrivateLocalCandidate` (personal local testing only with unmodified official
//! `ESICA_5.8.23.dmg`). Never bypasses macOS admin authorization or Epson EULA,
//! and never removes the shared official Epson ICA driver on uninstall.

use std::cmp::Ordering;

pub const OFFICIAL_ICA_APP_PATH: &str = "/Library/Image Capture/Devices/EPSON Scanner.app";
pub const OFFICIAL_ICA_REQUIRED_VERSION: &str = "5.8.23";
pub const OFFICIAL_ICA_TEAM_ID: &str = "TXAEAV5RN4";
pub const OFFICIAL_ICA_RECEIPT_ID: &str = "com.epson.pkg.EpsonScannerICADriver.arm";
pub const OFFICIAL_ICA_DMG_FILENAME: &str = "ESICA_5.8.23.dmg";
pub const OFFICIAL_ICA_DMG_SHA256: &str =
    "3dee4cd767cb069e2dbe84397f91aebd12061a2181f517a59a28efa52ed0b1e2";
pub const OFFICIAL_EPSON_DOWNLOAD_URL: &str =
    "https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201";
pub const APP_INSTALL_PATH: &str = "/Applications/MISAKA Scan.app";
pub const INSTALL_RECEIPT_REL_PATH: &str =
    "Library/Application Support/MISAKA Scan/install-manifest.json";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DistributionMode {
    PublicSourceOnly,
    PrivateLocalCandidate,
}

impl DistributionMode {
    pub fn label(self) -> &'static str {
        match self {
            Self::PublicSourceOnly => "public",
            Self::PrivateLocalCandidate => "private-local-only",
        }
    }

    pub fn allows_bundled_vendor_dmg(self) -> bool {
        matches!(self, Self::PrivateLocalCandidate)
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IcaDriverProbe {
    pub bundle_exists: bool,
    pub bundle_version: Option<String>,
    pub codesign_strict_ok: bool,
    pub team_identifier: Option<String>,
    pub receipt_present: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum IcaDriverDecision {
    SkipAlreadyInstalled { version: String },
    InstallOfficialRequired,
    UpgradeOfficialRecommended { current_version: String },
    RefuseUnknownOrTampered { reason: String },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct InstallExecutionPlan {
    pub skip_ica_install: bool,
    pub install_official_ica_via_system_installer: bool,
    pub guide_user_to_official_download: bool,
    pub install_misaka_app: bool,
    pub write_misaka_receipt: bool,
    pub requires_admin_auth: bool,
    pub distribution_label: &'static str,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UninstallPlan {
    pub remove_paths: Vec<String>,
    pub preserve_official_ica_driver: bool,
}

/// Compares dotted numeric versions such as `"5.8.23"` and `"5.8.24"`.
/// Returns `None` if either version string is empty or contains non-numeric components.
pub fn compare_dotted_versions(a: &str, b: &str) -> Option<Ordering> {
    let parse = |s: &str| -> Option<Vec<u64>> {
        let trimmed = s.trim();
        if trimmed.is_empty() {
            return None;
        }
        let mut parts = Vec::new();
        for seg in trimmed.split('.') {
            if seg.is_empty() || !seg.bytes().all(|c| c.is_ascii_digit()) {
                return None;
            }
            parts.push(seg.parse::<u64>().ok()?);
        }
        Some(parts)
    };
    let va = parse(a)?;
    let vb = parse(b)?;
    let max_len = va.len().max(vb.len());
    for i in 0..max_len {
        let na = *va.get(i).unwrap_or(&0);
        let nb = *vb.get(i).unwrap_or(&0);
        match na.cmp(&nb) {
            Ordering::Equal => continue,
            other => return Some(other),
        }
    }
    Some(Ordering::Equal)
}

/// Evaluates whether the official Epson ICA driver is missing, already valid,
/// older official, or unknown/tampered (in which case installation MUST stop).
pub fn evaluate_ica_driver_state(probe: &IcaDriverProbe) -> IcaDriverDecision {
    if !probe.bundle_exists {
        return IcaDriverDecision::InstallOfficialRequired;
    }

    if !probe.codesign_strict_ok {
        return IcaDriverDecision::RefuseUnknownOrTampered {
            reason: "Existing EPSON Scanner.app failed strict code signature verification".into(),
        };
    }

    match probe.team_identifier.as_deref() {
        Some(OFFICIAL_ICA_TEAM_ID) => {}
        Some(other) => {
            return IcaDriverDecision::RefuseUnknownOrTampered {
                reason: format!(
                    "Unexpected TeamIdentifier '{other}' (expected {OFFICIAL_ICA_TEAM_ID})"
                ),
            };
        }
        None => {
            return IcaDriverDecision::RefuseUnknownOrTampered {
                reason: "Missing TeamIdentifier on existing EPSON Scanner.app".into(),
            };
        }
    }

    let Some(ref version) = probe.bundle_version else {
        return IcaDriverDecision::RefuseUnknownOrTampered {
            reason: "Missing CFBundleShortVersionString in existing EPSON Scanner.app".into(),
        };
    };

    match compare_dotted_versions(version, OFFICIAL_ICA_REQUIRED_VERSION) {
        Some(Ordering::Equal) | Some(Ordering::Greater) => {
            IcaDriverDecision::SkipAlreadyInstalled {
                version: version.clone(),
            }
        }
        Some(Ordering::Less) => IcaDriverDecision::UpgradeOfficialRecommended {
            current_version: version.clone(),
        },
        None => IcaDriverDecision::RefuseUnknownOrTampered {
            reason: format!("Unparseable version string '{version}' on existing EPSON Scanner.app"),
        },
    }
}

/// Computes the concrete install plan given the driver probe decision, distribution mode,
/// and whether a SHA-256-verified unmodified official `ESICA_5.8.23.dmg` is available.
pub fn plan_install_steps(
    decision: &IcaDriverDecision,
    mode: DistributionMode,
    verified_dmg_available: bool,
) -> Result<InstallExecutionPlan, String> {
    match decision {
        IcaDriverDecision::RefuseUnknownOrTampered { reason } => {
            Err(format!("Refusing to overwrite unknown/tampered ICA driver: {reason}"))
        }
        IcaDriverDecision::SkipAlreadyInstalled { .. } => Ok(InstallExecutionPlan {
            skip_ica_install: true,
            install_official_ica_via_system_installer: false,
            guide_user_to_official_download: false,
            install_misaka_app: true,
            write_misaka_receipt: true,
            requires_admin_auth: false,
            distribution_label: mode.label(),
        }),
        IcaDriverDecision::InstallOfficialRequired
        | IcaDriverDecision::UpgradeOfficialRecommended { .. } => {
            if verified_dmg_available {
                Ok(InstallExecutionPlan {
                    skip_ica_install: false,
                    install_official_ica_via_system_installer: true,
                    guide_user_to_official_download: false,
                    install_misaka_app: true,
                    write_misaka_receipt: true,
                    requires_admin_auth: true,
                    distribution_label: mode.label(),
                })
            } else {
                Ok(InstallExecutionPlan {
                    skip_ica_install: false,
                    install_official_ica_via_system_installer: false,
                    guide_user_to_official_download: true,
                    install_misaka_app: false,
                    write_misaka_receipt: false,
                    requires_admin_auth: false,
                    distribution_label: mode.label(),
                })
            }
        }
    }
}

/// Builds a safe uninstall plan that removes ONLY MISAKA Scan's own app and receipt
/// while ALWAYS preserving the shared official Epson ICA driver and its receipts.
pub fn plan_uninstall(app_exists: bool, receipt_exists: bool) -> UninstallPlan {
    let mut remove_paths = Vec::new();
    if app_exists {
        remove_paths.push(APP_INSTALL_PATH.to_string());
    }
    if receipt_exists {
        remove_paths.push(INSTALL_RECEIPT_REL_PATH.to_string());
    }
    UninstallPlan {
        remove_paths,
        preserve_official_ica_driver: true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compare_versions_handles_standard_and_invalid() {
        assert_eq!(compare_dotted_versions("5.8.23", "5.8.23"), Some(Ordering::Equal));
        assert_eq!(compare_dotted_versions("5.8.24", "5.8.23"), Some(Ordering::Greater));
        assert_eq!(compare_dotted_versions("5.8.22", "5.8.23"), Some(Ordering::Less));
        assert_eq!(compare_dotted_versions("5.8", "5.8.0"), Some(Ordering::Equal));
        assert_eq!(compare_dotted_versions("5.8.23-beta", "5.8.23"), None);
        assert_eq!(compare_dotted_versions("", "5.8.23"), None);
    }

    #[test]
    fn skips_when_official_5823_or_newer_verified() {
        let probe = IcaDriverProbe {
            bundle_exists: true,
            bundle_version: Some("5.8.23".into()),
            codesign_strict_ok: true,
            team_identifier: Some(OFFICIAL_ICA_TEAM_ID.into()),
            receipt_present: true,
        };
        assert_eq!(
            evaluate_ica_driver_state(&probe),
            IcaDriverDecision::SkipAlreadyInstalled {
                version: "5.8.23".into()
            }
        );
        let plan = plan_install_steps(
            &evaluate_ica_driver_state(&probe),
            DistributionMode::PublicSourceOnly,
            false,
        )
        .unwrap();
        assert!(plan.skip_ica_install);
        assert!(plan.install_misaka_app);
        assert!(!plan.requires_admin_auth);
    }

    #[test]
    fn skips_even_when_receipt_missing_if_bundle_signature_matches() {
        let probe = IcaDriverProbe {
            bundle_exists: true,
            bundle_version: Some("5.8.25".into()),
            codesign_strict_ok: true,
            team_identifier: Some(OFFICIAL_ICA_TEAM_ID.into()),
            receipt_present: false,
        };
        assert_eq!(
            evaluate_ica_driver_state(&probe),
            IcaDriverDecision::SkipAlreadyInstalled {
                version: "5.8.25".into()
            }
        );
    }

    #[test]
    fn requires_install_when_missing_and_respects_dmg_availability() {
        let probe = IcaDriverProbe {
            bundle_exists: false,
            bundle_version: None,
            codesign_strict_ok: false,
            team_identifier: None,
            receipt_present: false,
        };
        let dec = evaluate_ica_driver_state(&probe);
        assert_eq!(dec, IcaDriverDecision::InstallOfficialRequired);

        let public_no_dmg =
            plan_install_steps(&dec, DistributionMode::PublicSourceOnly, false).unwrap();
        assert!(public_no_dmg.guide_user_to_official_download);
        assert!(!public_no_dmg.install_misaka_app);
        assert_eq!(public_no_dmg.distribution_label, "public");

        let private_with_dmg =
            plan_install_steps(&dec, DistributionMode::PrivateLocalCandidate, true).unwrap();
        assert!(private_with_dmg.install_official_ica_via_system_installer);
        assert!(private_with_dmg.requires_admin_auth);
        assert!(private_with_dmg.install_misaka_app);
        assert_eq!(private_with_dmg.distribution_label, "private-local-only");
    }

    #[test]
    fn recommends_upgrade_for_older_official_driver() {
        let probe = IcaDriverProbe {
            bundle_exists: true,
            bundle_version: Some("5.8.19".into()),
            codesign_strict_ok: true,
            team_identifier: Some(OFFICIAL_ICA_TEAM_ID.into()),
            receipt_present: true,
        };
        assert_eq!(
            evaluate_ica_driver_state(&probe),
            IcaDriverDecision::UpgradeOfficialRecommended {
                current_version: "5.8.19".into()
            }
        );
    }

    #[test]
    fn refuses_unsigned_wrong_team_or_unparseable_driver() {
        let unsigned = IcaDriverProbe {
            bundle_exists: true,
            bundle_version: Some("5.8.23".into()),
            codesign_strict_ok: false,
            team_identifier: Some(OFFICIAL_ICA_TEAM_ID.into()),
            receipt_present: true,
        };
        assert!(matches!(
            evaluate_ica_driver_state(&unsigned),
            IcaDriverDecision::RefuseUnknownOrTampered { .. }
        ));

        let wrong_team = IcaDriverProbe {
            bundle_exists: true,
            bundle_version: Some("5.8.23".into()),
            codesign_strict_ok: true,
            team_identifier: Some("FAKE000000".into()),
            receipt_present: false,
        };
        assert!(matches!(
            evaluate_ica_driver_state(&wrong_team),
            IcaDriverDecision::RefuseUnknownOrTampered { .. }
        ));
        assert!(plan_install_steps(
            &evaluate_ica_driver_state(&wrong_team),
            DistributionMode::PrivateLocalCandidate,
            true
        )
        .is_err());

        let bad_ver = IcaDriverProbe {
            bundle_exists: true,
            bundle_version: Some("unknown".into()),
            codesign_strict_ok: true,
            team_identifier: Some(OFFICIAL_ICA_TEAM_ID.into()),
            receipt_present: false,
        };
        assert!(matches!(
            evaluate_ica_driver_state(&bad_ver),
            IcaDriverDecision::RefuseUnknownOrTampered { .. }
        ));
    }

    #[test]
    fn distribution_mode_vendor_bundling_gate() {
        assert!(!DistributionMode::PublicSourceOnly.allows_bundled_vendor_dmg());
        assert!(DistributionMode::PrivateLocalCandidate.allows_bundled_vendor_dmg());
    }

    #[test]
    fn uninstall_always_preserves_shared_official_ica_driver() {
        let plan = plan_uninstall(true, true);
        assert!(plan.preserve_official_ica_driver);
        assert_eq!(plan.remove_paths.len(), 2);
        for p in &plan.remove_paths {
            assert!(!p.to_lowercase().contains("epson"), "must not remove {p}");
            assert!(!p.to_lowercase().contains("image capture"), "must not remove {p}");
        }
        let empty = plan_uninstall(false, false);
        assert!(empty.preserve_official_ica_driver);
        assert!(empty.remove_paths.is_empty());
    }
}
