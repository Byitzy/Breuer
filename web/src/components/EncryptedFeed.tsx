"use client";

// The encrypted feed of one group: a family (section 5) or a joint event
// (section 8). Same post format, photos and local store for both.

import { useEffect, useRef, useState } from "react";
import { useApp } from "@/components/AppProvider";
import { useE2EE } from "@/components/E2EEProvider";
import { LockBadge, e2eeErrorText } from "@/components/e2ee/common";
import { Button, Card, ErrorText, Spinner, TextArea } from "@/components/ui";
import type { E2EE, StoredPost } from "@/lib/crypto/e2ee";
import type { PostAttachment } from "@/lib/crypto/formats";
import { relativeTime, shortDate } from "@/lib/dates";
import { useI18n } from "@/lib/i18n/I18nProvider";
import type { StringKey } from "@/lib/i18n/strings";
import { photoPair } from "@/lib/image";

const PAGE = 30;
const PRUNE_EVERY_MS = 10_000;

type FeedKind = "family" | "event";

const TEXT: Record<FeedKind, Record<"placeholder" | "waitingTitle" | "waitingBody" | "untrusted" | "error", StringKey>> = {
  family: {
    placeholder: "post_ph",
    waitingTitle: "feed_waiting_title",
    waitingBody: "feed_waiting_body",
    untrusted: "feed_untrusted_warning",
    error: "feed_error",
  },
  event: {
    placeholder: "event_post_ph",
    waitingTitle: "event_feed_waiting_title",
    waitingBody: "event_feed_waiting_body",
    untrusted: "event_untrusted_warning",
    error: "event_feed_error",
  },
};

export interface EncryptedFeedProps {
  e2ee: E2EE;
  /** a family id, or `event:<joint event id>` */
  scope: string;
  kind: FeedKind;
  nameOf: (userId: string) => string | null;
  /** called when a post's author has no known name (e.g. to reload names) */
  onUnknownAuthor?: () => void;
  canDelete: (post: StoredPost) => boolean;
  /** archived events: no composer */
  readOnly?: boolean;
}

export function EncryptedFeed({ e2ee, scope, kind, nameOf, onUnknownAuthor, canDelete, readOnly = false }: EncryptedFeedProps) {
  const { session } = useApp();
  const { tick } = useE2EE();
  const me = session!.user.id;
  const { t, locale } = useI18n();
  const text = TEXT[kind];
  const when = (iso: string) => {
    const r = relativeTime(iso);
    return r.kind === "date" ? shortDate(r.date, locale) : r.kind === "just_now" || r.kind === "yesterday" ? t(r.kind) : t(r.kind, { n: r.n });
  };

  const group = e2ee.familyStatus(scope);
  const [shown, setShown] = useState(PAGE);
  const [page, setPage] = useState<{ posts: StoredPost[]; more: boolean } | null>(null);
  const [error, setError] = useState("");
  const lastPrune = useRef(0);

  // Bring the group up to date as soon as the feed opens.
  useEffect(() => {
    void e2ee.syncFamily(scope);
  }, [e2ee, scope]);

  // Decrypted posts come from this browser's local store.
  useEffect(() => {
    let cancelled = false;
    e2ee
      .listPosts(scope, { limit: shown })
      .then(async (p) => {
        if (cancelled) return;
        setPage(p);
        if (p.posts.some((x) => x.author !== me && !nameOf(x.author))) onUnknownAuthor?.();
        if (Date.now() - lastPrune.current > PRUNE_EVERY_MS && p.posts.length) {
          lastPrune.current = Date.now();
          await e2ee.pruneDeleted(scope, p.posts).catch(() => 0);
        }
      })
      .catch((e) => {
        if (!cancelled) setError(e2eeErrorText(e, t));
      });
    return () => {
      cancelled = true;
    };
    // nameOf/onUnknownAuthor change with the member list; reloading posts for that is not needed.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [e2ee, scope, shown, tick, me, t]);

  async function remove(p: StoredPost) {
    if (!confirm(t("confirm_delete_post"))) return;
    setError("");
    try {
      await e2ee.deletePost(p);
    } catch (e) {
      setError(e2eeErrorText(e, t));
    }
  }

  if (group.kind === "waiting") {
    return (
      <Card className="flex flex-col gap-3" data-testid="feed-waiting">
        <h2 className="flex items-center gap-2 text-lg font-semibold">
          <span className="size-4 shrink-0 animate-spin rounded-full border-2 border-line border-t-accent" aria-hidden="true" />
          {t(text.waitingTitle)}
        </h2>
        <p className="text-muted">{t(text.waitingBody)}</p>
      </Card>
    );
  }
  if (group.kind === "not_member") {
    return kind === "event" ? <p className="text-muted">{t("event_join_prompt")}</p> : <ErrorText>{t(text.error)}</ErrorText>;
  }

  const unauthorized = group.kind === "ready" && group.unauthorized;
  const posts = page?.posts ?? [];

  return (
    <div className="flex flex-col gap-4">
      <div className="flex justify-end">
        <LockBadge label={t("e2ee_badge_long")} title={t("e2ee_badge_long")} />
      </div>
      {unauthorized && (
        <p role="alert" className="rounded-xl border border-danger p-3 text-danger" data-testid="feed-untrusted">
          {t(text.untrusted)}
        </p>
      )}
      {group.kind === "error" && <ErrorText>{t(text.error)}</ErrorText>}
      {group.kind === "ready" && !unauthorized && !readOnly && <Composer e2ee={e2ee} scope={scope} placeholder={t(text.placeholder)} />}
      <ErrorText>{error}</ErrorText>
      {group.kind === "loading" && !page ? (
        <Spinner />
      ) : posts.length === 0 ? (
        group.kind === "ready" && <p className="py-10 text-center text-muted">{t(kind === "family" ? "no_posts" : "events_none_posts")}</p>
      ) : (
        <>
          {posts.map((p) => (
            <Card key={p.messageId} className="flex flex-col gap-3" data-testid="post">
              <div className="flex items-start justify-between gap-2">
                <div>
                  <p className="font-semibold">{nameOf(p.author) ?? t(kind === "family" ? "family_member" : "event_member_other")}</p>
                  <p className="text-sm text-muted">
                    <time dateTime={p.sentAt} title={new Date(p.sentAt).toLocaleString()}>
                      {when(p.sentAt)}
                    </time>
                  </p>
                </div>
                {!readOnly && canDelete(p) && (
                  <Button variant="danger" className="min-h-9 px-2 text-sm" onClick={() => remove(p)}>
                    {t("delete")}
                  </Button>
                )}
              </div>
              {p.body && (
                <p className="whitespace-pre-wrap leading-relaxed" data-testid="post-body" dir="auto">
                  {p.body}
                </p>
              )}
              <PostPhotos e2ee={e2ee} attachments={p.attachments} />
            </Card>
          ))}
          {page?.more && (
            <Button variant="secondary" onClick={() => setShown((n) => n + PAGE)}>
              {t("older_posts")}
            </Button>
          )}
        </>
      )}
    </div>
  );
}

/** Each photo is a full image plus a thumbnail; show the thumbnail, open the full image on tap. */
function PostPhotos({ e2ee, attachments }: { e2ee: E2EE; attachments: PostAttachment[] }) {
  const fulls = attachments.filter((a) => a.role !== "thumb");
  const thumbs = attachments.filter((a) => a.role === "thumb");
  return (
    <>
      {fulls.map((full, i) => (
        <EncryptedPhoto key={full.path} e2ee={e2ee} full={full} thumb={thumbs[i] ?? null} />
      ))}
    </>
  );
}

const urlCache = new Map<string, Promise<string>>();

function decryptedUrl(e2ee: E2EE, a: PostAttachment): Promise<string> {
  let p = urlCache.get(a.path);
  if (!p) {
    p = e2ee.attachmentBytes(a).then((bytes) => URL.createObjectURL(new Blob([bytes as BlobPart], { type: a.mime })));
    p.catch(() => urlCache.delete(a.path));
    urlCache.set(a.path, p);
  }
  return p;
}

function EncryptedPhoto({ e2ee, full, thumb }: { e2ee: E2EE; full: PostAttachment; thumb: PostAttachment | null }) {
  const { t } = useI18n();
  const [showFull, setShowFull] = useState(!thumb);
  const target = showFull || !thumb ? full : thumb;
  const [urls, setUrls] = useState<Record<string, string | null>>({});

  useEffect(() => {
    let cancelled = false;
    decryptedUrl(e2ee, target).then(
      (url) => !cancelled && setUrls((u) => ({ ...u, [target.path]: url })),
      () => !cancelled && setUrls((u) => ({ ...u, [target.path]: null })),
    );
    return () => {
      cancelled = true;
    };
  }, [e2ee, target]);

  // While the full image loads, keep showing the thumbnail.
  const url = urls[target.path] ?? (thumb ? urls[thumb.path] : undefined);
  if (urls[target.path] === null) return <p className="text-sm text-muted">{t("photo_unavailable")}</p>;
  if (!url) {
    return <div className="w-full animate-pulse rounded-xl bg-accent-soft" style={{ aspectRatio: `${full.w} / ${full.h}` }} />;
  }
  return (
    <button type="button" className="block w-full" onClick={() => setShowFull(true)} disabled={showFull}>
      {/* eslint-disable-next-line @next/next/no-img-element -- decrypted in the browser, served from a blob URL */}
      <img src={url} alt="" width={full.w} height={full.h} data-testid="post-photo" className="h-auto w-full rounded-xl border border-line" />
    </button>
  );
}

function Composer({ e2ee, scope, placeholder }: { e2ee: E2EE; scope: string; placeholder: string }) {
  const [body, setBody] = useState("");
  const [file, setFileState] = useState<File | null>(null);
  const [preview, setPreview] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const fileInput = useRef<HTMLInputElement>(null);
  const { t } = useI18n();

  function setFile(f: File | null) {
    setFileState(f);
    setPreview((old) => {
      if (old) URL.revokeObjectURL(old);
      return f ? URL.createObjectURL(f) : null;
    });
  }

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    try {
      const photos = file ? [await photoPair(file)] : [];
      await e2ee.sendPost(scope, body.trim(), photos);
      setBody("");
      setFile(null);
      if (fileInput.current) fileInput.current.value = "";
    } catch (err) {
      setError(e2eeErrorText(err, t));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Card>
      <form onSubmit={submit} className="flex flex-col gap-3">
        <TextArea
          aria-label={t("write_post")}
          placeholder={placeholder}
          rows={3}
          maxLength={5000}
          value={body}
          dir="auto"
          onChange={(e) => setBody(e.target.value)}
        />
        {preview && (
          <div className="relative">
            {/* eslint-disable-next-line @next/next/no-img-element -- local preview */}
            <img src={preview} alt={t("selected_photo")} className="max-h-64 rounded-xl border border-line" />
            <Button
              type="button"
              variant="secondary"
              className="absolute end-2 top-2 min-h-9 px-3 text-sm"
              onClick={() => {
                setFile(null);
                if (fileInput.current) fileInput.current.value = "";
              }}
            >
              {t("remove")}
            </Button>
          </div>
        )}
        <ErrorText>{error}</ErrorText>
        <div className="flex items-center justify-between gap-2">
          <label className="inline-flex min-h-11 cursor-pointer items-center gap-2 rounded-xl px-3 font-medium text-muted hover:bg-accent-soft hover:text-ink">
            <CameraIcon />
            {t("photo")}
            <input
              ref={fileInput}
              type="file"
              accept="image/*"
              className="sr-only"
              onChange={(e) => setFile(e.target.files?.[0] ?? null)}
            />
          </label>
          <Button type="submit" disabled={busy || (!body.trim() && !file)}>
            {busy ? t("posting") : t("post")}
          </Button>
        </div>
      </form>
    </Card>
  );
}

function CameraIcon() {
  return (
    <svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <path d="M4 8h3l2-3h6l2 3h3a1 1 0 0 1 1 1v10a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1z" />
      <circle cx="12" cy="13.5" r="3.5" />
    </svg>
  );
}
