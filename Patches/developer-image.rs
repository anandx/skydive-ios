// Included by the app's private DeviceHubFFI build, after peer verification.
mod developer_image {
    use super::*;
    use ddi_client::RsdService as _;
    use ddi_client::cryptexd::{Cryptex1Assets, CryptexdClient, install_ddi};
    use sha2::{Digest, Sha256};
    use std::{
        ffi::{CStr, c_char},
        sync::Mutex,
    };

    // One explicit setup attempt for one authenticated peer. Discovery and
    // normal sessions cannot opt in. Swift clears unconsumed requests on exit.
    static REQUEST: Mutex<Option<String>> = Mutex::new(None);

    /// The caller supplies a NUL-terminated UTF-8 device ID valid for this call.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn skyphone_prepare_image(device: *const c_char) -> bool {
        if device.is_null() {
            return false;
        }
        // SAFETY: Swift's withCString keeps the buffer alive until we return.
        let Ok(id) = unsafe { CStr::from_ptr(device) }.to_str() else {
            return false;
        };
        let Ok(mut slot) = REQUEST.lock() else {
            return false;
        };
        if id.is_empty() || slot.is_some() {
            return false;
        }
        *slot = Some(id.to_owned());
        true
    }

    #[unsafe(no_mangle)]
    pub extern "C" fn skyphone_cancel_image_request() {
        if let Ok(mut slot) = REQUEST.lock() {
            slot.take();
        }
    }

    pub(super) fn take_request(id: &str) -> bool {
        let Ok(mut slot) = REQUEST.lock() else {
            return false;
        };
        slot.take_if(|requested| requested == id).is_some()
    }

    // Bridge the two versions of idevice over the same authenticated tunnel.
    #[derive(Debug)]
    struct Tunnel<'a, P>(&'a mut P);
    impl<P: RsdProvider> ddi_client::provider::RsdProvider for Tunnel<'_, P> {
        async fn connect_to_service_port(
            &mut self,
            port: u16,
        ) -> Result<Box<dyn ddi_client::ReadWrite>, ddi_client::IdeviceError> {
            let stream = self
                .0
                .connect_to_service_port(port)
                .await
                .map_err(|_| ddi_client::IdeviceError::NotFound)?;
            Ok(Box::new(stream))
        }
    }

    const SOURCE: &str = "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/76b9671e92e25ee2edd461ddf2e16de42b5fde5a/PersonalizedImages/Xcode_iOS_DDI_Cryptex";
    const FILES: [(&str, &str); 5] = [
        (
            "BuildManifest.plist",
            "82dfaea6380c3c4e4c9f2d367b0f8524d3ccf3669ad5ce7d4a4f84b9daed61cb",
        ),
        (
            "Image.dmg",
            "e4b0de4bdf85edaacd01da60813e19aace08c727acb4ceb0e5309c7a3d2d8cea",
        ),
        (
            "Image.dmg.trustcache",
            "d679b8aba65c3b38a0effb50c6e64865bcf83501bf614e212bd1343731b540ba",
        ),
        (
            "Image.dmg.cryptex_info",
            "d4cc2a0ac05e7df055e508a121188f046e0c811fb51df3196b47fa6d27631dfc",
        ),
        (
            "Image.dmg.root_hash",
            "757685da3dbc0d572682359ae9fb6ddcc53bf46f9af178359d55a03c6d40f500",
        ),
    ];

    fn verified(bytes: &[u8], digest: &str) -> bool {
        format!("{:x}", Sha256::digest(bytes)) == digest
    }

    async fn download() -> Result<Cryptex1Assets, PublicFailure> {
        let mut files = Vec::new();
        for (name, digest) in FILES {
            let response = ddi_client::http::get(format!("{SOURCE}/{name}"))
                .await
                .map_err(|_| developer_image_connection_failed())?;
            if response.status != 200 || !verified(&response.body, digest) {
                return Err(developer_image_unavailable());
            }
            files.push(response.body);
        }
        let [manifest, image, trust, info, volume]: [Vec<u8>; 5] = files
            .try_into()
            .map_err(|_| developer_image_unavailable())?;
        let manifest = plist::from_bytes(&manifest).map_err(|_| developer_image_incompatible())?;
        let identity = ddi_client::tss::select_cryptex_build_identity(&manifest)
            .map_err(|_| developer_image_incompatible())?;
        Ok(Cryptex1Assets::from_parts(
            image,
            trust,
            info,
            volume,
            identity.clone(),
        ))
    }

    // The generic client treats malformed lists as empty. Require positive
    // evidence of absence before starting a download or asking Apple to sign.
    fn has_image(reply: Option<&plist::Value>) -> Result<bool, PublicFailure> {
        let entries = reply
            .and_then(plist::Value::as_dictionary)
            .and_then(|d| d.get("remote-cryptex-array"))
            .and_then(plist::Value::as_array)
            .ok_or_else(developer_image_connection_failed)?;
        for entry in entries {
            let id = entry
                .as_dictionary()
                .and_then(|d| d.get("remote-cryptex-identifier"))
                .and_then(plist::Value::as_string)
                .filter(|s| !s.is_empty())
                .ok_or_else(developer_image_connection_failed)?;
            if id == "com.apple.MobileAsset.DDI" {
                return Ok(true);
            }
        }
        Ok(false)
    }

    async fn installed(
        tunnel: &mut impl ddi_client::provider::RsdProvider,
        services: &mut ddi_client::rsd::RsdHandshake,
    ) -> Result<bool, PublicFailure> {
        let client = CryptexdClient::connect_rsd(tunnel, services)
            .await
            .map_err(|_| developer_image_connection_failed())?;
        let reply = client
            .invoke("copy-installed", Default::default())
            .await
            .map_err(|_| developer_image_connection_failed())?;
        has_image(reply.as_ref())
    }

    pub(super) async fn prepare(
        provider: &mut impl RsdProvider,
        handshake: &mut RsdHandshake,
        port: u16,
        target: &PeerRecord,
    ) -> Result<RsdHandshake, PublicFailure> {
        // Keep Developer Mode checks. Legacy image lookup can be ambiguous on
        // iOS 27, so consult the Cryptex inventory before attempting any write.
        match verify_developer_readiness(provider, handshake).await {
            Ok(_) => return Err(developer_image_incompatible()),
            Err(e)
                if e.code == "developer_image_unavailable"
                    || e.code.starts_with("developer_image_lookup_") => {}
            Err(e) => return Err(e),
        }
        let stream = provider
            .connect_to_service_port(port)
            .await
            .map_err(|_| developer_image_connection_failed())?;
        let mut services = ddi_client::rsd::RsdHandshake::new(stream)
            .await
            .map_err(|_| developer_image_connection_failed())?;
        if services
            .properties
            .get("UniqueDeviceID")
            .and_then(plist::Value::as_string)
            != Some(target.device_id.as_str())
        {
            return Err(invalid_rsd_metadata());
        }
        let mut tunnel = Tunnel(provider);
        if installed(&mut tunnel, &mut services).await? {
            return Err(developer_image_incompatible());
        }
        let assets = download().await?;
        if !installed(&mut tunnel, &mut services).await? {
            install_ddi(&mut tunnel, &mut services, &assets)
                .await
                .map_err(|_| developer_image_unavailable())?;
        }

        // The original RSD snapshot predates registration of the new services.
        for _ in 0..12 {
            tokio::time::sleep(Duration::from_millis(500)).await;
            let stream = provider
                .connect_to_service_port(port)
                .await
                .map_err(|_| developer_image_connection_failed())?;
            let refreshed = RsdHandshake::new(stream)
                .await
                .map_err(|_| developer_image_connection_failed())?;
            if refreshed.services.contains_key(SCREENSHOT_SERVICE)
                && refreshed.services.contains_key(UNIVERSAL_HID_SERVICE)
            {
                return Ok(refreshed);
            }
        }
        Err(developer_image_connection_failed())
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        #[test]
        fn missing_image_requires_an_unambiguous_inventory() {
            use plist::{Dictionary, Value};
            assert!(has_image(None).is_err());
            let mut reply = Dictionary::new();
            assert!(has_image(Some(&Value::Dictionary(reply.clone()))).is_err());
            let mut check = |entries| {
                reply.insert("remote-cryptex-array".into(), Value::Array(entries));
                has_image(Some(&Value::Dictionary(reply.clone())))
            };
            assert!(check(vec![Value::Dictionary(Dictionary::new())]).is_err());
            assert!(!check(vec![]).unwrap());
            let mut item = Dictionary::new();
            item.insert(
                "remote-cryptex-identifier".into(),
                "com.apple.MobileAsset.DDI".into(),
            );
            assert!(check(vec![Value::Dictionary(item)]).unwrap());
        }
        #[test]
        fn authorization_is_single_use_and_scoped_to_selected_peer() {
            assert!(!take_request("phone"));
            assert!(unsafe { skyphone_prepare_image(c"phone".as_ptr()) });
            assert!(!take_request("another"));
            assert!(take_request("phone"));
            assert!(!take_request("phone"));
            assert!(unsafe { skyphone_prepare_image(c"phone".as_ptr()) });
            skyphone_cancel_image_request();
            assert!(!take_request("phone"));
        }

        #[test]
        fn rejects_modified_payloads() {
            let digest = format!("{:x}", Sha256::digest(b"original"));
            assert!(verified(b"original", &digest));
            assert!(!verified(b"updated", &digest));
        }

        #[test]
        #[ignore = "downloads the pinned Apple developer image"]
        fn fetch_and_validate_image() {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            let assets = runtime.block_on(download()).unwrap();
            assert!(assets.nonce_domain().is_ok());
            assert!(assets.cryptex1_properties().is_ok());
        }
    }
}
