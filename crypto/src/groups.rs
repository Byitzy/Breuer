//! MLS groups: create, add and remove devices, join from a Welcome, encrypt
//! and process messages.
//!
//! # Commits and the server's compare-and-set
//!
//! Adding or removing devices, or refreshing this device's own leaf
//! ([`Device::self_update`]), creates a *pending* commit and returns its
//! bytes (plus a Welcome for new devices). The app sends the commit to the
//! server together with the epoch it builds on ([`CommitBundle::epoch`]).
//! The server accepts it only if that is still the group's current epoch.
//!
//! - Accepted: call [`Device::merge_pending_commit`], then deliver the
//!   Welcome.
//! - Rejected (another commit won): call [`Device::clear_pending_commit`],
//!   fetch and process the winning commit with [`Device::process_message`],
//!   then create the commit again.
//!
//! Processing a commit from another member while a commit of our own is
//! pending also discards ours (only one commit per epoch can win), and
//! [`ProcessedMessage::CommitApplied::discarded_own_pending_commit`] says so.
//!
//! The server may fan every message back to its author: an echoed
//! application message yields [`ProcessedMessage::OwnMessage`], an echoed
//! (or duplicate) commit yields [`ProcessedMessage::StaleCommit`]. Each
//! application message can be decrypted only once per device (its key is
//! deleted after use), so the app stores the plaintext it needs to keep.
//!
//! All handshake and application messages use MLS `PrivateMessage` framing.
//! New members receive the ratchet tree inside the Welcome.

use std::collections::BTreeSet;

use openmls::prelude::*;
use openmls_traits::OpenMlsProvider;
use tls_codec::Deserialize as _;

use crate::device::{CIPHERSUITE, Device, MemberId, Provider, member_id_from_credential};
use crate::error::{CryptoError, Result};

/// Past epochs whose secrets are kept, so that messages sent just before a
/// commit (and ordered after it by the server) can still be decrypted.
pub const MAX_PAST_EPOCHS: usize = 3;
/// Upper bound on a group id's length.
pub const MAX_GROUP_ID_LEN: usize = 255;

/// A commit ready to be sent to the server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommitBundle {
    /// The MLS commit message (TLS-encoded `MLSMessage`), for every current
    /// member.
    pub commit: Vec<u8>,
    /// The MLS Welcome message (TLS-encoded `MLSMessage`) for the added
    /// devices, if any were added.
    pub welcome: Option<Vec<u8>>,
    /// The epoch this commit builds on (the server's compare-and-set value).
    pub epoch: u64,
    /// The group's epoch once the commit is merged.
    pub new_epoch: u64,
}

/// A device in a group, with its MLS signature key so the app can check it
/// against the owner's signed device list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GroupMember {
    pub member: MemberId,
    pub signature_public_key: Vec<u8>,
}

/// Result of joining a group from a Welcome.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JoinedGroup {
    pub group_id: Vec<u8>,
    pub epoch: u64,
    /// The device that added us.
    pub added_by: MemberId,
    pub members: Vec<GroupMember>,
}

/// What an incoming group message turned out to be.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProcessedMessage {
    /// An application message (feed post, chat message, ...).
    Application {
        plaintext: Vec<u8>,
        sender: MemberId,
        epoch: u64,
    },
    /// A commit from another member, now merged.
    CommitApplied {
        committer: MemberId,
        new_epoch: u64,
        added: Vec<GroupMember>,
        removed: Vec<GroupMember>,
        /// True when this device was removed; the group is no longer usable
        /// and should be deleted with [`Device::delete_group`].
        self_removed: bool,
        /// True when this device had a pending commit that is now discarded.
        discarded_own_pending_commit: bool,
    },
    /// A message this device sent itself, echoed back by the server. There
    /// is nothing to do.
    OwnMessage,
    /// A commit for an epoch this device has already moved past: its own
    /// merged commit fanned back by the server, or a duplicate delivery.
    /// There is nothing to do.
    StaleCommit { epoch: u64 },
}

fn create_config() -> MlsGroupCreateConfig {
    MlsGroupCreateConfig::builder()
        .ciphersuite(CIPHERSUITE)
        .use_ratchet_tree_extension(true)
        .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
        .max_past_epochs(MAX_PAST_EPOCHS)
        .build()
}

fn join_config() -> MlsGroupJoinConfig {
    MlsGroupJoinConfig::builder()
        .use_ratchet_tree_extension(true)
        .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
        .max_past_epochs(MAX_PAST_EPOCHS)
        .build()
}

fn storage_err(e: impl std::fmt::Debug) -> CryptoError {
    CryptoError::Storage(format!("{e:?}"))
}

/// Parses and verifies an uploaded KeyPackage (TLS-encoded `MLSMessage`).
pub(crate) fn parse_key_package(provider: &Provider, bytes: &[u8]) -> Result<KeyPackage> {
    let msg = MlsMessageIn::tls_deserialize_exact(bytes)?;
    let kp_in = match msg.extract() {
        MlsMessageBodyIn::KeyPackage(kp) => kp,
        _ => return Err(CryptoError::Decoding("not a key package".into())),
    };
    let kp = kp_in
        .validate(provider.crypto(), ProtocolVersion::Mls10)
        .map_err(|e| CryptoError::InvalidInput(format!("invalid key package: {e:?}")))?;
    if kp.ciphersuite() != CIPHERSUITE {
        return Err(CryptoError::InvalidInput(
            "key package has the wrong ciphersuite".into(),
        ));
    }
    member_id_from_credential(kp.leaf_node().credential())?;
    Ok(kp)
}

fn group_member(credential: &Credential, signature_key: &[u8]) -> Result<GroupMember> {
    Ok(GroupMember {
        member: member_id_from_credential(credential)?,
        signature_public_key: signature_key.to_vec(),
    })
}

fn members_of(group: &MlsGroup) -> Result<Vec<GroupMember>> {
    group
        .members()
        .map(|m| group_member(&m.credential, &m.signature_key))
        .collect()
}

impl Device {
    fn check_group_id(group_id: &[u8]) -> Result<()> {
        if group_id.is_empty() || group_id.len() > MAX_GROUP_ID_LEN {
            return Err(CryptoError::InvalidInput(format!(
                "group id must be 1 to {MAX_GROUP_ID_LEN} bytes"
            )));
        }
        Ok(())
    }

    fn load_group(&self, group_id: &[u8]) -> Result<MlsGroup> {
        Self::check_group_id(group_id)?;
        MlsGroup::load(self.provider.storage(), &GroupId::from_slice(group_id))
            .map_err(storage_err)?
            .ok_or(CryptoError::GroupNotFound)
    }

    fn load_active_group(&self, group_id: &[u8]) -> Result<MlsGroup> {
        let group = self.load_group(group_id)?;
        if !group.is_active() {
            return Err(CryptoError::NotAMember);
        }
        Ok(group)
    }

    /// Creates a new group with this device as its only member. The group id
    /// is chosen by the caller (for example the family's id).
    pub fn create_group(&mut self, group_id: &[u8]) -> Result<()> {
        Self::check_group_id(group_id)?;
        let gid = GroupId::from_slice(group_id);
        if MlsGroup::load(self.provider.storage(), &gid)
            .map_err(storage_err)?
            .is_some()
        {
            return Err(CryptoError::GroupAlreadyExists);
        }
        MlsGroup::new_with_group_id(
            &self.provider,
            &self.signer,
            &create_config(),
            gid,
            self.credential_with_key()?,
        )
        .map_err(CryptoError::mls)?;
        self.groups.insert(group_id.to_vec());
        Ok(())
    }

    /// Creates a pending commit adding the devices behind `key_packages`.
    /// See the module docs for how to merge or clear it.
    pub fn add_devices(
        &mut self,
        group_id: &[u8],
        key_packages: &[Vec<u8>],
    ) -> Result<CommitBundle> {
        let mut group = self.load_active_group(group_id)?;
        if group.pending_commit().is_some() {
            return Err(CryptoError::PendingCommit);
        }
        if key_packages.is_empty() {
            return Err(CryptoError::InvalidInput("no key packages".into()));
        }
        let mut present: BTreeSet<MemberId> =
            members_of(&group)?.into_iter().map(|m| m.member).collect();
        let mut kps = Vec::with_capacity(key_packages.len());
        for bytes in key_packages {
            let kp = parse_key_package(&self.provider, bytes)?;
            let who = member_id_from_credential(kp.leaf_node().credential())?;
            if !present.insert(who.clone()) {
                return Err(CryptoError::MemberAlreadyInGroup(who.to_string()));
            }
            kps.push(kp);
        }
        let epoch = group.epoch().as_u64();
        let (commit, welcome, _group_info) = group
            .add_members(&self.provider, &self.signer, &kps)
            .map_err(CryptoError::mls)?;
        Ok(CommitBundle {
            commit: commit.to_bytes().map_err(CryptoError::mls)?,
            welcome: Some(welcome.to_bytes().map_err(CryptoError::mls)?),
            epoch,
            new_epoch: epoch + 1,
        })
    }

    /// Creates a pending commit removing the given devices.
    pub fn remove_devices(
        &mut self,
        group_id: &[u8],
        devices: &[MemberId],
    ) -> Result<CommitBundle> {
        let mut group = self.load_active_group(group_id)?;
        if group.pending_commit().is_some() {
            return Err(CryptoError::PendingCommit);
        }
        if devices.is_empty() {
            return Err(CryptoError::InvalidInput("no devices to remove".into()));
        }
        let mut indexes = Vec::with_capacity(devices.len());
        for who in devices {
            if *who == self.member {
                return Err(CryptoError::InvalidInput(
                    "a device cannot remove itself; another member must remove it".into(),
                ));
            }
            let index = group
                .members()
                .find(|m| member_id_from_credential(&m.credential).ok().as_ref() == Some(who))
                .map(|m| m.index)
                .ok_or_else(|| CryptoError::MemberNotFound(who.to_string()))?;
            if !indexes.contains(&index) {
                indexes.push(index);
            }
        }
        let epoch = group.epoch().as_u64();
        let (commit, welcome, _group_info) = group
            .remove_members(&self.provider, &self.signer, &indexes)
            .map_err(CryptoError::mls)?;
        Ok(CommitBundle {
            commit: commit.to_bytes().map_err(CryptoError::mls)?,
            welcome: welcome
                .map(|w| w.to_bytes().map_err(CryptoError::mls))
                .transpose()?,
            epoch,
            new_epoch: epoch + 1,
        })
    }

    /// Creates a pending commit that only refreshes this device's own leaf
    /// (new HPKE encryption key, same credential and signature key). It adds
    /// and removes nobody, so it carries no Welcome.
    ///
    /// Used to claim a newly created group: the founder posts this commit
    /// with epoch 0, and only the device whose commit the server accepts
    /// keeps its group (the others clear the commit, delete the group and
    /// wait for a Welcome). Also useful after joining with a last-resort
    /// KeyPackage, whose leaf key is shared with other groups. Merge or clear
    /// it exactly like the commits of [`Device::add_devices`].
    pub fn self_update(&mut self, group_id: &[u8]) -> Result<CommitBundle> {
        let mut group = self.load_active_group(group_id)?;
        if group.pending_commit().is_some() {
            return Err(CryptoError::PendingCommit);
        }
        let epoch = group.epoch().as_u64();
        let bundle = group
            .self_update(&self.provider, &self.signer, LeafNodeParameters::default())
            .map_err(CryptoError::mls)?;
        let (commit, welcome, _group_info) = bundle.into_messages();
        Ok(CommitBundle {
            commit: commit.to_bytes().map_err(CryptoError::mls)?,
            welcome: welcome
                .map(|w| w.to_bytes().map_err(CryptoError::mls))
                .transpose()?,
            epoch,
            new_epoch: epoch + 1,
        })
    }

    /// True when the group has a commit waiting for the server's answer.
    pub fn has_pending_commit(&self, group_id: &[u8]) -> Result<bool> {
        Ok(self.load_group(group_id)?.pending_commit().is_some())
    }

    /// Applies our pending commit after the server accepted it. Returns the
    /// new epoch.
    pub fn merge_pending_commit(&mut self, group_id: &[u8]) -> Result<u64> {
        let mut group = self.load_active_group(group_id)?;
        if group.pending_commit().is_none() {
            return Err(CryptoError::NoPendingCommit);
        }
        group
            .merge_pending_commit(&self.provider)
            .map_err(CryptoError::mls)?;
        Ok(group.epoch().as_u64())
    }

    /// Discards our pending commit after the server rejected it.
    pub fn clear_pending_commit(&mut self, group_id: &[u8]) -> Result<()> {
        let mut group = self.load_group(group_id)?;
        if group.pending_commit().is_none() {
            return Err(CryptoError::NoPendingCommit);
        }
        group
            .clear_pending_commit(self.provider.storage())
            .map_err(storage_err)
    }

    /// Joins a group from a Welcome (TLS-encoded `MLSMessage`). Consumes the
    /// matching one-time KeyPackage private key.
    pub fn join_group(&mut self, welcome: &[u8]) -> Result<JoinedGroup> {
        let msg = MlsMessageIn::tls_deserialize_exact(welcome)?;
        let welcome = match msg.extract() {
            MlsMessageBodyIn::Welcome(w) => w,
            _ => return Err(CryptoError::UnexpectedMessage("not a welcome".into())),
        };
        if welcome.ciphersuite() != CIPHERSUITE {
            return Err(CryptoError::InvalidInput(
                "welcome has the wrong ciphersuite".into(),
            ));
        }
        let staged = StagedWelcome::new_from_welcome(&self.provider, &join_config(), welcome, None)
            .map_err(CryptoError::mls)?;
        let added_by = member_id_from_credential(
            staged
                .welcome_sender()
                .map_err(CryptoError::mls)?
                .credential(),
        )?;
        let group = staged
            .into_group(&self.provider)
            .map_err(CryptoError::mls)?;
        let group_id = group.group_id().to_vec();
        self.groups.insert(group_id.clone());
        Ok(JoinedGroup {
            group_id,
            epoch: group.epoch().as_u64(),
            added_by,
            members: members_of(&group)?,
        })
    }

    /// Encrypts an application message for the group's current epoch.
    pub fn encrypt_message(&mut self, group_id: &[u8], plaintext: &[u8]) -> Result<Vec<u8>> {
        let mut group = self.load_active_group(group_id)?;
        if group.pending_commit().is_some() {
            return Err(CryptoError::PendingCommit);
        }
        let out = group
            .create_message(&self.provider, &self.signer, plaintext)
            .map_err(CryptoError::mls)?;
        out.to_bytes().map_err(CryptoError::mls)
    }

    /// Processes one incoming group message (in the server's order).
    pub fn process_message(&mut self, group_id: &[u8], message: &[u8]) -> Result<ProcessedMessage> {
        let mut group = self.load_active_group(group_id)?;
        let msg = MlsMessageIn::tls_deserialize_exact(message)?;
        let protocol = msg
            .try_into_protocol_message()
            .map_err(|_| CryptoError::UnexpectedMessage("not a group message".into()))?;
        if protocol.group_id().as_slice() != group_id {
            return Err(CryptoError::WrongGroup);
        }
        // The server accepts one commit per epoch, so a handshake message for
        // an older epoch is one we already applied (usually our own).
        if protocol.is_handshake_message() && protocol.epoch() < group.epoch() {
            return Ok(ProcessedMessage::StaleCommit {
                epoch: protocol.epoch().as_u64(),
            });
        }
        let processed = group
            .process_message(&self.provider, protocol)
            .map_err(CryptoError::mls)?;
        let epoch = processed.epoch().as_u64();
        let credential = processed.credential().clone();
        match processed.into_content() {
            ProcessedMessageContent::ApplicationMessage(app) => Ok(ProcessedMessage::Application {
                plaintext: app.into_bytes(),
                sender: member_id_from_credential(&credential)?,
                epoch,
            }),
            ProcessedMessageContent::StagedCommitMessage(staged) => {
                let committer = member_id_from_credential(&credential)?;
                let added = staged
                    .add_proposals()
                    .map(|p| {
                        let leaf = p.add_proposal().key_package().leaf_node();
                        group_member(leaf.credential(), leaf.signature_key().as_slice())
                    })
                    .collect::<Result<Vec<_>>>()?;
                let removed = staged
                    .remove_proposals()
                    .map(|p| {
                        let index = p.remove_proposal().removed();
                        let m = group.member_at(index).ok_or_else(|| {
                            CryptoError::Mls("removed leaf is not a member".into())
                        })?;
                        group_member(&m.credential, &m.signature_key)
                    })
                    .collect::<Result<Vec<_>>>()?;
                let self_removed = staged.self_removed();
                let discarded_own_pending_commit = group.pending_commit().is_some();
                group
                    .merge_staged_commit(&self.provider, *staged)
                    .map_err(CryptoError::mls)?;
                Ok(ProcessedMessage::CommitApplied {
                    committer,
                    new_epoch: group.epoch().as_u64(),
                    added,
                    removed,
                    self_removed,
                    discarded_own_pending_commit,
                })
            }
            ProcessedMessageContent::OwnPrivateMessage
            | ProcessedMessageContent::OwnPendingCommit => Ok(ProcessedMessage::OwnMessage),
            ProcessedMessageContent::ProposalMessage(_)
            | ProcessedMessageContent::ExternalJoinProposalMessage(_) => Err(
                CryptoError::UnexpectedMessage("standalone proposals are not used".into()),
            ),
            #[allow(unreachable_patterns)]
            _ => Err(CryptoError::UnexpectedMessage(
                "unsupported message content".into(),
            )),
        }
    }

    /// The group's current epoch.
    pub fn group_epoch(&self, group_id: &[u8]) -> Result<u64> {
        Ok(self.load_group(group_id)?.epoch().as_u64())
    }

    /// The group's current members (one entry per device).
    pub fn group_members(&self, group_id: &[u8]) -> Result<Vec<GroupMember>> {
        members_of(&self.load_group(group_id)?)
    }

    /// True while this device is a member of the group.
    pub fn is_group_active(&self, group_id: &[u8]) -> Result<bool> {
        Ok(self.load_group(group_id)?.is_active())
    }

    /// Ids of the groups stored on this device.
    pub fn group_ids(&self) -> Vec<Vec<u8>> {
        self.groups.iter().cloned().collect()
    }

    /// Deletes all local state of a group (after leaving or being removed).
    pub fn delete_group(&mut self, group_id: &[u8]) -> Result<()> {
        let mut group = self.load_group(group_id)?;
        group.delete(self.provider.storage()).map_err(storage_err)?;
        self.groups.remove(group_id);
        Ok(())
    }
}
