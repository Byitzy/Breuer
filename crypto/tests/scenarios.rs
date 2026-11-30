//! End-to-end scenarios with several in-memory devices and a simulated
//! server that orders messages and does compare-and-set on the epoch.

use breuer_crypto::*;

const FAMILY: &[u8] = b"family-breuer";

/// The server's view of one group: current epoch and the ordered log.
struct Server {
    epoch: u64,
    log: Vec<Vec<u8>>,
}

impl Server {
    fn new() -> Self {
        Self {
            epoch: 0,
            log: Vec::new(),
        }
    }

    /// Compare-and-set: accept a commit only if it builds on the current
    /// epoch.
    fn post_commit(&mut self, bundle: &CommitBundle) -> bool {
        if bundle.epoch != self.epoch {
            return false;
        }
        self.epoch = bundle.new_epoch;
        self.log.push(bundle.commit.clone());
        true
    }

    fn post_message(&mut self, msg: Vec<u8>) {
        self.log.push(msg);
    }
}

fn device(user: &str, dev: &str) -> Device {
    Device::new(user, dev).unwrap()
}

fn kp(d: &Device) -> Vec<u8> {
    d.generate_key_packages(1).unwrap().remove(0)
}

fn who(user: &str, dev: &str) -> MemberId {
    MemberId {
        user_id: user.into(),
        device_id: dev.into(),
    }
}

fn expect_app(result: ProcessedMessage) -> (Vec<u8>, MemberId) {
    match result {
        ProcessedMessage::Application {
            plaintext, sender, ..
        } => (plaintext, sender),
        other => panic!("expected application message, got {other:?}"),
    }
}

/// Sends `text` from `from` and checks every device in `to` reads it.
fn send_and_check(from: &mut Device, to: &mut [&mut Device], text: &str) -> Vec<u8> {
    let ct = from.encrypt_message(FAMILY, text.as_bytes()).unwrap();
    for d in to.iter_mut() {
        let (plain, sender) = expect_app(d.process_message(FAMILY, &ct).unwrap());
        assert_eq!(plain, text.as_bytes());
        assert_eq!(&sender, from.member_id());
    }
    ct
}

/// Alice's phone creates the family group and adds her tablet and Bob.
fn family_of_three() -> (Device, Device, Device, Server) {
    let mut alice_phone = device("alice", "phone");
    let mut alice_tablet = device("alice", "tablet");
    let mut bob = device("bob", "phone");
    let mut server = Server::new();

    alice_phone.create_group(FAMILY).unwrap();
    assert_eq!(alice_phone.group_epoch(FAMILY).unwrap(), 0);
    let bundle = alice_phone
        .add_devices(FAMILY, &[kp(&alice_tablet), kp(&bob)])
        .unwrap();
    assert_eq!((bundle.epoch, bundle.new_epoch), (0, 1));
    assert!(alice_phone.has_pending_commit(FAMILY).unwrap());
    assert!(server.post_commit(&bundle));
    assert_eq!(alice_phone.merge_pending_commit(FAMILY).unwrap(), 1);
    // The server fans the commit back to its author too: nothing to do.
    assert_eq!(
        alice_phone.process_message(FAMILY, &bundle.commit),
        Ok(ProcessedMessage::StaleCommit { epoch: 0 })
    );
    assert_eq!(alice_phone.group_epoch(FAMILY).unwrap(), 1);

    let welcome = bundle.welcome.unwrap();
    for d in [&mut alice_tablet, &mut bob] {
        let joined = d.join_group(&welcome).unwrap();
        assert_eq!(joined.group_id, FAMILY);
        assert_eq!(joined.epoch, 1);
        assert_eq!(joined.added_by, who("alice", "phone"));
        assert_eq!(joined.members.len(), 3);
    }
    (alice_phone, alice_tablet, bob, server)
}

#[test]
fn family_group_messages_and_removal() {
    let (mut alice_phone, mut alice_tablet, mut bob, mut server) = family_of_three();

    // Everyone talks to everyone.
    let m1 = send_and_check(
        &mut alice_phone,
        &mut [&mut alice_tablet, &mut bob],
        "Shabbat at 5",
    );
    send_and_check(
        &mut alice_tablet,
        &mut [&mut alice_phone, &mut bob],
        "from the tablet",
    );
    send_and_check(
        &mut bob,
        &mut [&mut alice_phone, &mut alice_tablet],
        "see you there",
    );
    // A message key is deleted after use: no second decryption.
    assert!(bob.process_message(FAMILY, &m1).is_err());
    // The server echoes a device's own message back: nothing to do.
    assert_eq!(
        alice_phone.process_message(FAMILY, &m1).unwrap(),
        ProcessedMessage::OwnMessage
    );

    // Members list on every device.
    let mut members: Vec<MemberId> = alice_phone
        .group_members(FAMILY)
        .unwrap()
        .into_iter()
        .map(|m| m.member)
        .collect();
    members.sort();
    assert_eq!(
        members,
        vec![
            who("alice", "phone"),
            who("alice", "tablet"),
            who("bob", "phone")
        ]
    );

    // Keep a copy of Bob's state from before his removal.
    let bob_before = Device::import_state(&bob.export_state().unwrap()).unwrap();

    // Alice's tablet removes Bob.
    let removal = alice_tablet
        .remove_devices(FAMILY, &[who("bob", "phone")])
        .unwrap();
    assert!(removal.welcome.is_none());
    assert!(server.post_commit(&removal));
    assert_eq!(alice_tablet.merge_pending_commit(FAMILY).unwrap(), 2);

    match alice_phone
        .process_message(FAMILY, &removal.commit)
        .unwrap()
    {
        ProcessedMessage::CommitApplied {
            committer,
            new_epoch,
            added,
            removed,
            self_removed,
            discarded_own_pending_commit,
        } => {
            assert_eq!(committer, who("alice", "tablet"));
            assert_eq!(new_epoch, 2);
            assert!(added.is_empty());
            assert_eq!(removed.len(), 1);
            assert_eq!(removed[0].member, who("bob", "phone"));
            assert_eq!(removed[0].signature_public_key, bob.signature_public_key());
            assert!(!self_removed);
            assert!(!discarded_own_pending_commit);
        }
        other => panic!("unexpected {other:?}"),
    }
    // A duplicate delivery, and the author's own copy, are stale.
    assert_eq!(
        alice_phone.process_message(FAMILY, &removal.commit),
        Ok(ProcessedMessage::StaleCommit { epoch: 1 })
    );
    assert_eq!(
        alice_tablet.process_message(FAMILY, &removal.commit),
        Ok(ProcessedMessage::StaleCommit { epoch: 1 })
    );
    match bob.process_message(FAMILY, &removal.commit).unwrap() {
        ProcessedMessage::CommitApplied { self_removed, .. } => assert!(self_removed),
        other => panic!("unexpected {other:?}"),
    }
    assert!(!bob.is_group_active(FAMILY).unwrap());
    assert_eq!(alice_phone.group_members(FAMILY).unwrap().len(), 2);

    // A post after the removal: Alice's devices read it, Bob cannot.
    let after = alice_phone
        .encrypt_message(FAMILY, b"after Bob left")
        .unwrap();
    server.post_message(after.clone());
    let (plain, _) = expect_app(alice_tablet.process_message(FAMILY, &after).unwrap());
    assert_eq!(plain, b"after Bob left");
    assert_eq!(
        bob.process_message(FAMILY, &after),
        Err(CryptoError::NotAMember)
    );
    assert_eq!(
        bob.encrypt_message(FAMILY, b"hi"),
        Err(CryptoError::NotAMember)
    );
    // Not even a copy of Bob's state from before the removal can read it.
    let mut bob_before = bob_before;
    assert!(bob_before.process_message(FAMILY, &after).is_err());

    bob.delete_group(FAMILY).unwrap();
    assert!(bob.group_ids().is_empty());
    assert_eq!(bob.group_epoch(FAMILY), Err(CryptoError::GroupNotFound));
}

#[test]
fn new_member_sees_only_posts_from_the_day_they_join() {
    let mut alice = device("alice", "phone");
    let mut carol = device("carol", "phone");
    let mut server = Server::new();
    alice.create_group(FAMILY).unwrap();

    let old_post = alice
        .encrypt_message(FAMILY, b"before Carol joined")
        .unwrap();
    server.post_message(old_post.clone());

    let bundle = alice.add_devices(FAMILY, &[kp(&carol)]).unwrap();
    assert!(server.post_commit(&bundle));
    alice.merge_pending_commit(FAMILY).unwrap();
    carol.join_group(bundle.welcome.as_ref().unwrap()).unwrap();

    // Carol cannot read the earlier post.
    assert!(carol.process_message(FAMILY, &old_post).is_err());

    // She can read new ones.
    let new_post = alice.encrypt_message(FAMILY, b"welcome Carol").unwrap();
    let (plain, sender) = expect_app(carol.process_message(FAMILY, &new_post).unwrap());
    assert_eq!(plain, b"welcome Carol");
    assert_eq!(sender, who("alice", "phone"));
}

#[test]
fn group_survives_state_export_and_import() {
    let (mut alice_phone, mut alice_tablet, bob, _server) = family_of_three();
    let mut bob = bob;
    send_and_check(&mut alice_phone, &mut [&mut alice_tablet, &mut bob], "one");
    send_and_check(&mut bob, &mut [&mut alice_phone, &mut alice_tablet], "two");

    // Bob's app is killed; state is sealed at rest and restored.
    let key = StateKey::generate().unwrap();
    let sealed = seal_state(&bob.export_state().unwrap(), &key).unwrap();
    drop(bob);
    let mut bob = Device::import_state(&open_state(&sealed, &key).unwrap()).unwrap();
    assert_eq!(bob.group_epoch(FAMILY).unwrap(), 1);
    assert_eq!(bob.group_ids(), vec![FAMILY.to_vec()]);

    send_and_check(
        &mut alice_tablet,
        &mut [&mut alice_phone, &mut bob],
        "three",
    );
    send_and_check(&mut bob, &mut [&mut alice_phone, &mut alice_tablet], "four");

    // The restored device can still commit.
    let mut carol = device("carol", "phone");
    let bundle = bob.add_devices(FAMILY, &[kp(&carol)]).unwrap();
    bob.merge_pending_commit(FAMILY).unwrap();
    alice_phone.process_message(FAMILY, &bundle.commit).unwrap();
    alice_tablet
        .process_message(FAMILY, &bundle.commit)
        .unwrap();
    carol.join_group(bundle.welcome.as_ref().unwrap()).unwrap();
    send_and_check(
        &mut carol,
        &mut [&mut alice_phone, &mut alice_tablet, &mut bob],
        "five",
    );
}

#[test]
fn concurrent_commits_one_wins_other_retries() {
    let mut phone = device("alice", "phone");
    let mut tablet = device("alice", "tablet");
    let mut bob = device("bob", "phone");
    let mut carol = device("carol", "phone");
    let mut server = Server::new();

    phone.create_group(FAMILY).unwrap();
    let b = phone.add_devices(FAMILY, &[kp(&tablet)]).unwrap();
    assert!(server.post_commit(&b));
    phone.merge_pending_commit(FAMILY).unwrap();
    tablet.join_group(b.welcome.as_ref().unwrap()).unwrap();

    // Both of Alice's devices commit on epoch 1 at the same time.
    let carol_kp = kp(&carol);
    let from_phone = phone.add_devices(FAMILY, &[kp(&bob)]).unwrap();
    let from_tablet = tablet
        .add_devices(FAMILY, std::slice::from_ref(&carol_kp))
        .unwrap();
    assert_eq!(from_phone.epoch, 1);
    assert_eq!(from_tablet.epoch, 1);

    // The phone's arrives first and wins; the tablet's is rejected.
    assert!(server.post_commit(&from_phone));
    assert!(!server.post_commit(&from_tablet));
    phone.merge_pending_commit(FAMILY).unwrap();
    bob.join_group(from_phone.welcome.as_ref().unwrap())
        .unwrap();

    // While a commit is pending the tablet cannot send or commit again.
    assert_eq!(
        tablet.encrypt_message(FAMILY, b"x"),
        Err(CryptoError::PendingCommit)
    );
    assert_eq!(
        tablet.add_devices(FAMILY, std::slice::from_ref(&carol_kp)),
        Err(CryptoError::PendingCommit)
    );

    // The tablet clears its commit, processes the winner and retries.
    tablet.clear_pending_commit(FAMILY).unwrap();
    assert!(!tablet.has_pending_commit(FAMILY).unwrap());
    match tablet.process_message(FAMILY, &from_phone.commit).unwrap() {
        ProcessedMessage::CommitApplied {
            added, new_epoch, ..
        } => {
            assert_eq!(new_epoch, 2);
            assert_eq!(added.len(), 1);
            assert_eq!(added[0].member, who("bob", "phone"));
        }
        other => panic!("unexpected {other:?}"),
    }
    let retry = tablet.add_devices(FAMILY, &[carol_kp]).unwrap();
    assert_eq!(retry.epoch, 2);
    assert!(server.post_commit(&retry));
    tablet.merge_pending_commit(FAMILY).unwrap();
    for d in [&mut phone, &mut bob] {
        match d.process_message(FAMILY, &retry.commit).unwrap() {
            ProcessedMessage::CommitApplied {
                added, new_epoch, ..
            } => {
                assert_eq!(new_epoch, 3);
                assert_eq!(added[0].member, who("carol", "phone"));
            }
            other => panic!("unexpected {other:?}"),
        }
    }
    carol.join_group(retry.welcome.as_ref().unwrap()).unwrap();
    // The rejected attempt's Welcome must never have been delivered; Carol
    // could not use it now anyway (her key package is consumed).
    assert!(
        carol
            .join_group(from_tablet.welcome.as_ref().unwrap())
            .is_err()
    );

    for epoch_device in [&phone, &tablet, &bob, &carol] {
        assert_eq!(epoch_device.group_epoch(FAMILY).unwrap(), 3);
    }
    send_and_check(
        &mut carol,
        &mut [&mut phone, &mut tablet, &mut bob],
        "hello all",
    );
    send_and_check(
        &mut tablet,
        &mut [&mut phone, &mut bob, &mut carol],
        "hi Carol",
    );
}

#[test]
fn foreign_commit_discards_own_pending_commit() {
    let mut phone = device("alice", "phone");
    let mut tablet = device("alice", "tablet");
    let bob = device("bob", "phone");
    let carol = device("carol", "phone");
    phone.create_group(FAMILY).unwrap();
    let b = phone.add_devices(FAMILY, &[kp(&tablet)]).unwrap();
    phone.merge_pending_commit(FAMILY).unwrap();
    tablet.join_group(b.welcome.as_ref().unwrap()).unwrap();

    let winner = phone.add_devices(FAMILY, &[kp(&bob)]).unwrap();
    phone.merge_pending_commit(FAMILY).unwrap();
    tablet.add_devices(FAMILY, &[kp(&carol)]).unwrap();
    match tablet.process_message(FAMILY, &winner.commit).unwrap() {
        ProcessedMessage::CommitApplied {
            discarded_own_pending_commit,
            ..
        } => assert!(discarded_own_pending_commit),
        other => panic!("unexpected {other:?}"),
    }
    assert!(!tablet.has_pending_commit(FAMILY).unwrap());
    assert_eq!(tablet.group_epoch(FAMILY).unwrap(), 2);
}

#[test]
fn message_from_previous_epoch_still_decrypts() {
    let (mut alice_phone, mut alice_tablet, mut bob, _server) = family_of_three();
    // Bob posts at epoch 1; before it is delivered, a commit moves the
    // group to epoch 2 (the server ordered the commit first).
    let late = bob.encrypt_message(FAMILY, b"sent at epoch 1").unwrap();
    let carol = device("carol", "phone");
    let c = alice_phone.add_devices(FAMILY, &[kp(&carol)]).unwrap();
    alice_phone.merge_pending_commit(FAMILY).unwrap();
    alice_tablet.process_message(FAMILY, &c.commit).unwrap();
    let (plain, sender) = expect_app(alice_tablet.process_message(FAMILY, &late).unwrap());
    assert_eq!(plain, b"sent at epoch 1");
    assert_eq!(sender, who("bob", "phone"));
    let (plain, _) = expect_app(alice_phone.process_message(FAMILY, &late).unwrap());
    assert_eq!(plain, b"sent at epoch 1");
}

#[test]
fn group_api_rejects_bad_input() {
    let (mut alice_phone, _tablet, mut bob, _server) = family_of_three();
    // Same device twice, or already a member.
    let dave = device("dave", "phone");
    let dave_kp = kp(&dave);
    assert!(matches!(
        alice_phone.add_devices(FAMILY, &[dave_kp.clone(), kp(&dave)]),
        Err(CryptoError::MemberAlreadyInGroup(_))
    ));
    let bob_again = Device::new("bob", "phone").unwrap();
    assert!(matches!(
        alice_phone.add_devices(FAMILY, &[kp(&bob_again)]),
        Err(CryptoError::MemberAlreadyInGroup(_))
    ));
    assert!(alice_phone.add_devices(FAMILY, &[]).is_err());
    assert!(alice_phone.add_devices(FAMILY, &[vec![1, 2, 3]]).is_err());
    // A tampered key package fails verification.
    let mut bad = dave_kp.clone();
    let n = bad.len();
    bad[n - 5] ^= 1;
    assert!(alice_phone.add_devices(FAMILY, &[bad]).is_err());
    // Removal of non-members or of oneself.
    assert!(matches!(
        alice_phone.remove_devices(FAMILY, &[who("dave", "phone")]),
        Err(CryptoError::MemberNotFound(_))
    ));
    assert!(
        alice_phone
            .remove_devices(FAMILY, &[who("alice", "phone")])
            .is_err()
    );
    assert!(alice_phone.remove_devices(FAMILY, &[]).is_err());
    // No pending commit to merge or clear.
    assert_eq!(
        alice_phone.merge_pending_commit(FAMILY),
        Err(CryptoError::NoPendingCommit)
    );
    assert_eq!(
        alice_phone.clear_pending_commit(FAMILY),
        Err(CryptoError::NoPendingCommit)
    );
    // Unknown groups and duplicates.
    assert_eq!(
        alice_phone.group_epoch(b"nope"),
        Err(CryptoError::GroupNotFound)
    );
    assert_eq!(
        alice_phone.create_group(FAMILY),
        Err(CryptoError::GroupAlreadyExists)
    );
    assert!(alice_phone.create_group(b"").is_err());
    // A message for another group.
    alice_phone.create_group(b"other").unwrap();
    let other_msg = alice_phone.encrypt_message(b"other", b"x").unwrap();
    bob.create_group(b"other").unwrap();
    assert_eq!(
        bob.process_message(FAMILY, &other_msg),
        Err(CryptoError::WrongGroup)
    );
    // Garbage and wrong message kinds.
    assert!(bob.process_message(FAMILY, &[0, 1, 2]).is_err());
    assert!(bob.join_group(&[0, 1, 2]).is_err());
    assert!(matches!(
        bob.join_group(&other_msg),
        Err(CryptoError::UnexpectedMessage(_))
    ));
    let ct = alice_phone.encrypt_message(FAMILY, b"secret").unwrap();
    let mut tampered = ct.clone();
    let n = tampered.len();
    tampered[n - 3] ^= 1;
    assert!(bob.process_message(FAMILY, &tampered).is_err());
}

#[test]
fn device_lists_vouch_for_group_members() {
    let (mut alice_phone, alice_tablet, bob, _server) = family_of_three();
    let alice_identity = alice_phone.generate_identity().unwrap();
    let list = DeviceList {
        user_id: "alice".into(),
        version: 1,
        devices: vec![
            DeviceEntry {
                device_id: "phone".into(),
                mls_signature_public_key: alice_phone.signature_public_key(),
                added_at_unix: 1,
            },
            DeviceEntry {
                device_id: "tablet".into(),
                mls_signature_public_key: alice_tablet.signature_public_key(),
                added_at_unix: 2,
            },
        ],
    };
    let signed = alice_phone
        .sign_device_list(&list)
        .unwrap()
        .to_bytes()
        .unwrap();

    // Bob checks every Alice device in the group against her signed list.
    let verified = SignedDeviceList::from_bytes(&signed)
        .unwrap()
        .verify(&alice_identity, None)
        .unwrap();
    for m in bob.group_members(FAMILY).unwrap() {
        if m.member.user_id == "alice" {
            assert!(verified.authorizes(&m.member.device_id, &m.signature_public_key));
        }
    }
    // A device the server slipped in would not be authorized.
    let rogue = device("alice", "laptop");
    assert!(!verified.authorizes("laptop", &rogue.signature_public_key()));
}

#[test]
fn new_device_by_approval_and_by_recovery_code() {
    // First device: identity key, recovery code, backup.
    let mut phone = device("alice", "phone");
    phone.generate_identity().unwrap();
    let code = generate_recovery_code().unwrap();
    let backup_key = backup_key_from_recovery_code(&code).unwrap();
    let history = b"encrypted app history".to_vec();
    let blob = seal_backup(
        &backup_key,
        &BackupPayload {
            user_id: "alice".into(),
            identity_secret_key: phone.identity().unwrap().secret_bytes().to_vec(),
            history: history.clone(),
        },
    )
    .unwrap();

    // Path A: the phone approves a new tablet.
    let mut tablet = device("alice", "tablet");
    let link = LinkSecret::new("tablet").unwrap();
    let qr = link.request().to_bytes().unwrap();
    let (response, phone_code) = approve_link(
        &LinkRequest::from_bytes(&qr).unwrap(),
        &LinkPayload {
            user_id: "alice".into(),
            identity_secret_key: phone.identity().unwrap().secret_bytes().to_vec(),
            backup_key: backup_key.as_bytes().to_vec(),
        },
    )
    .unwrap();
    let (payload, tablet_code) = link
        .complete(&LinkResponse::from_bytes(&response.to_bytes().unwrap()).unwrap())
        .unwrap();
    assert_eq!(phone_code, tablet_code);
    tablet
        .set_identity_secret(&payload.identity_secret_key)
        .unwrap();
    assert_eq!(tablet.identity_public_key(), phone.identity_public_key());
    let restored =
        open_backup(&BackupKey::from_bytes(&payload.backup_key).unwrap(), &blob).unwrap();
    assert_eq!(restored.history, history);

    // The tablet signs the new device list.
    let list = DeviceList {
        user_id: "alice".into(),
        version: 2,
        devices: vec![DeviceEntry {
            device_id: "tablet".into(),
            mls_signature_public_key: tablet.signature_public_key(),
            added_at_unix: 10,
        }],
    };
    let signed = tablet.sign_device_list(&list).unwrap();
    assert!(
        signed
            .verify(&phone.identity_public_key().unwrap(), None)
            .is_ok()
    );

    // Path B: a replacement phone types the recovery code.
    let mut new_phone = device("alice", "phone-2");
    let key = backup_key_from_recovery_code(&code).unwrap();
    let restored = open_backup(&key, &blob).unwrap();
    new_phone
        .set_identity_secret(&restored.identity_secret_key)
        .unwrap();
    assert_eq!(new_phone.identity_public_key(), phone.identity_public_key());
    assert_eq!(restored.history, history);
}

#[test]
fn attachments_travel_inside_group_messages() {
    let (mut alice_phone, _tablet, mut bob, _server) = family_of_three();
    let photo = vec![42u8; 50_000];
    let (uploaded, key) = encrypt_attachment(&photo).unwrap();
    let post = alice_phone
        .encrypt_message(FAMILY, &key.to_bytes())
        .unwrap();
    let (plain, _) = expect_app(bob.process_message(FAMILY, &post).unwrap());
    let key = AttachmentKey::from_bytes(&plain).unwrap();
    assert_eq!(decrypt_attachment(&uploaded, &key).unwrap(), photo);
}

#[test]
fn founder_self_update_claims_group_at_epoch_zero() {
    let mut alice = device("alice", "phone");
    let mut bob = device("bob", "phone");
    let mut server = Server::new();

    alice.create_group(FAMILY).unwrap();
    assert_eq!(alice.group_epoch(FAMILY).unwrap(), 0);
    let claim = alice.self_update(FAMILY).unwrap();
    assert_eq!((claim.epoch, claim.new_epoch), (0, 1));
    assert!(claim.welcome.is_none());
    assert!(alice.has_pending_commit(FAMILY).unwrap());
    assert_eq!(
        alice.self_update(FAMILY).unwrap_err(),
        CryptoError::PendingCommit
    );
    assert!(server.post_commit(&claim));
    assert_eq!(alice.merge_pending_commit(FAMILY).unwrap(), 1);
    assert_eq!(alice.group_epoch(FAMILY).unwrap(), 1);
    assert_eq!(alice.group_members(FAMILY).unwrap().len(), 1);

    // Bob joins; a later self-update by Alice is an ordinary commit for him.
    let add = alice.add_devices(FAMILY, &[kp(&bob)]).unwrap();
    assert!(server.post_commit(&add));
    alice.merge_pending_commit(FAMILY).unwrap();
    bob.join_group(add.welcome.as_ref().unwrap()).unwrap();
    let key_before = alice.group_members(FAMILY).unwrap();

    let update = alice.self_update(FAMILY).unwrap();
    assert!(server.post_commit(&update));
    assert_eq!(alice.merge_pending_commit(FAMILY).unwrap(), 3);
    match bob.process_message(FAMILY, &update.commit).unwrap() {
        ProcessedMessage::CommitApplied {
            committer,
            new_epoch,
            added,
            removed,
            self_removed,
            discarded_own_pending_commit,
        } => {
            assert_eq!(committer, who("alice", "phone"));
            assert_eq!(new_epoch, 3);
            assert!(added.is_empty() && removed.is_empty());
            assert!(!self_removed && !discarded_own_pending_commit);
        }
        other => panic!("{other:?}"),
    }
    // Same credential and signature key after the update.
    assert_eq!(alice.group_members(FAMILY).unwrap(), key_before);
    assert_eq!(bob.group_members(FAMILY).unwrap(), key_before);
    send_and_check(&mut alice, &mut [&mut bob], "after the update");
    send_and_check(&mut bob, &mut [&mut alice], "reply");

    // Bob also refreshes his leaf; the echo of Alice's commit is stale.
    let bob_update = bob.self_update(FAMILY).unwrap();
    assert!(server.post_commit(&bob_update));
    bob.merge_pending_commit(FAMILY).unwrap();
    alice.process_message(FAMILY, &bob_update.commit).unwrap();
    assert_eq!(
        alice.process_message(FAMILY, &update.commit).unwrap(),
        ProcessedMessage::StaleCommit { epoch: 2 }
    );
    send_and_check(&mut alice, &mut [&mut bob], "epoch 4");
}

#[test]
fn two_founders_race_one_wins_other_joins_by_welcome() {
    let mut alice = device("alice", "phone");
    let mut bob = device("bob", "phone");
    let mut server = Server::new();

    // Both see epoch 0 and no local group, so both try to found it.
    alice.create_group(FAMILY).unwrap();
    bob.create_group(FAMILY).unwrap();
    let alice_claim = alice.self_update(FAMILY).unwrap();
    let bob_claim = bob.self_update(FAMILY).unwrap();

    // The server accepts Alice's commit; Bob's builds on epoch 0 too and is
    // rejected (epoch_conflict).
    assert!(server.post_commit(&alice_claim));
    assert!(!server.post_commit(&bob_claim));
    assert_eq!(alice.merge_pending_commit(FAMILY).unwrap(), 1);

    bob.clear_pending_commit(FAMILY).unwrap();
    bob.delete_group(FAMILY).unwrap();
    assert!(bob.group_ids().is_empty());
    assert_eq!(
        bob.group_epoch(FAMILY).unwrap_err(),
        CryptoError::GroupNotFound
    );

    // Alice reconciles membership and adds Bob; Bob joins from the Welcome.
    let add = alice.add_devices(FAMILY, &[kp(&bob)]).unwrap();
    assert!(server.post_commit(&add));
    alice.merge_pending_commit(FAMILY).unwrap();
    let joined = bob.join_group(add.welcome.as_ref().unwrap()).unwrap();
    assert_eq!(joined.group_id, FAMILY);
    assert_eq!(joined.epoch, 2);
    assert_eq!(joined.added_by, who("alice", "phone"));
    assert_eq!(bob.group_ids(), vec![FAMILY.to_vec()]);
    send_and_check(&mut alice, &mut [&mut bob], "welcome, Bob");
    send_and_check(&mut bob, &mut [&mut alice], "thanks");
}

#[test]
fn last_resort_key_package_serves_several_welcomes() {
    let mut alice = device("alice", "phone");
    let mut carol = device("carol", "phone");
    let mut bob = device("bob", "phone");
    let last_resort = bob.generate_last_resort_key_package().unwrap();

    alice.create_group(b"group-one").unwrap();
    carol.create_group(b"group-two").unwrap();

    let first = alice
        .add_devices(b"group-one", std::slice::from_ref(&last_resort))
        .unwrap();
    alice.merge_pending_commit(b"group-one").unwrap();
    let second = carol
        .add_devices(b"group-two", std::slice::from_ref(&last_resort))
        .unwrap();
    carol.merge_pending_commit(b"group-two").unwrap();

    let j1 = bob.join_group(first.welcome.as_ref().unwrap()).unwrap();
    let j2 = bob.join_group(second.welcome.as_ref().unwrap()).unwrap();
    assert_eq!(j1.group_id, b"group-one");
    assert_eq!(j2.group_id, b"group-two");
    assert_eq!(bob.group_ids().len(), 2);

    let ct = alice.encrypt_message(b"group-one", b"one").unwrap();
    assert_eq!(
        expect_app(bob.process_message(b"group-one", &ct).unwrap()).0,
        b"one"
    );
    let ct = carol.encrypt_message(b"group-two", b"two").unwrap();
    assert_eq!(
        expect_app(bob.process_message(b"group-two", &ct).unwrap()).0,
        b"two"
    );

    // Bob rotates the shared leaf key in each group.
    for (gid, peer) in [
        (&b"group-one"[..], &mut alice),
        (&b"group-two"[..], &mut carol),
    ] {
        let upd = bob.self_update(gid).unwrap();
        bob.merge_pending_commit(gid).unwrap();
        peer.process_message(gid, &upd.commit).unwrap();
        let ct = bob.encrypt_message(gid, b"rotated").unwrap();
        assert_eq!(
            expect_app(peer.process_message(gid, &ct).unwrap()).0,
            b"rotated"
        );
    }

    // A one-time package, by contrast, is consumed by its first Welcome.
    let one_time = kp(&bob);
    alice.create_group(b"group-three").unwrap();
    carol.create_group(b"group-four").unwrap();
    let w3 = alice
        .add_devices(b"group-three", std::slice::from_ref(&one_time))
        .unwrap();
    let w4 = carol
        .add_devices(b"group-four", std::slice::from_ref(&one_time))
        .unwrap();
    bob.join_group(w3.welcome.as_ref().unwrap()).unwrap();
    assert!(bob.join_group(w4.welcome.as_ref().unwrap()).is_err());
}
