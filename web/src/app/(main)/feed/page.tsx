"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { useApp } from "@/components/AppProvider";
import { Button, Card, ErrorText, Spinner, TextArea, errorMessage } from "@/components/ui";
import { relativeTime, shortDate } from "@/lib/dates";
import { useI18n } from "@/lib/i18n/I18nProvider";
import { toJpeg } from "@/lib/image";
import { MEDIA_BUCKET, supabase } from "@/lib/supabase";
import { isAdmin, type Post } from "@/lib/types";
import { useFamilyPeople } from "@/lib/useFamilyPeople";

const PAGE = 30;

async function fetchPosts(familyId: string, before?: string): Promise<Post[]> {
  let q = supabase()
    .from("posts")
    .select("*")
    .eq("family_id", familyId)
    .order("created_at", { ascending: false })
    .limit(PAGE);
  if (before) q = q.lt("created_at", before);
  const { data, error } = await q;
  if (error) throw error;
  return (data ?? []) as Post[];
}

export default function FeedPage() {
  const { session, currentFamilyId, currentRole } = useApp();
  const familyId = currentFamilyId!;
  const me = session!.user.id;
  const { nameOf, reload: reloadPeople } = useFamilyPeople(familyId);
  const { t, locale } = useI18n();
  const when = (iso: string) => {
    const r = relativeTime(iso);
    return r.kind === "date" ? shortDate(r.date, locale) : r.kind === "just_now" || r.kind === "yesterday" ? t(r.kind) : t(r.kind, { n: r.n });
  };

  const [posts, setPosts] = useState<Post[]>([]);
  const [urls, setUrls] = useState<Record<string, string>>({});
  const [loading, setLoading] = useState(true);
  const [hasMore, setHasMore] = useState(false);
  const [error, setError] = useState("");

  const signUrls = useCallback(async (ps: Post[]) => {
    const paths = ps.map((p) => p.image_path).filter((p): p is string => !!p);
    if (!paths.length) return;
    const { data } = await supabase().storage.from(MEDIA_BUCKET).createSignedUrls(paths, 3600);
    if (data) {
      setUrls((u) => {
        const next = { ...u };
        for (const d of data) if (d.path && d.signedUrl) next[d.path] = d.signedUrl;
        return next;
      });
    }
  }, []);

  const applyPage = useCallback(
    (page: Post[], append: boolean) => {
      setPosts((prev) => (append ? [...prev, ...page] : page));
      setHasMore(page.length === PAGE);
      void signUrls(page);
    },
    [signUrls],
  );

  // The page remounts when the family changes (keyed in the layout), so loading starts true.
  useEffect(() => {
    let cancelled = false;
    fetchPosts(familyId)
      .then((page) => {
        if (!cancelled) applyPage(page, false);
      })
      .catch((e) => {
        if (!cancelled) setError(errorMessage(e));
      })
      .finally(() => {
        if (!cancelled) setLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [familyId, applyPage]);

  async function loadOlder() {
    try {
      applyPage(await fetchPosts(familyId, posts[posts.length - 1]?.created_at), true);
    } catch (e) {
      setError(errorMessage(e));
    }
  }

  // Live updates for new and deleted posts in this family.
  useEffect(() => {
    const sb = supabase();
    const channel = sb
      .channel(`posts:${familyId}`)
      .on(
        "postgres_changes",
        { event: "INSERT", schema: "public", table: "posts", filter: `family_id=eq.${familyId}` },
        (payload) => {
          const p = payload.new as Post;
          setPosts((prev) => (prev.some((x) => x.id === p.id) ? prev : [p, ...prev]));
          void signUrls([p]);
          if (p.author_id !== me) void reloadPeople();
        },
      )
      .on("postgres_changes", { event: "DELETE", schema: "public", table: "posts" }, (payload) => {
        const id = (payload.old as { id?: string }).id;
        if (id) setPosts((prev) => prev.filter((x) => x.id !== id));
      })
      .subscribe();
    return () => {
      void sb.removeChannel(channel);
    };
  }, [familyId, me, signUrls, reloadPeople]);

  async function remove(p: Post) {
    if (!confirm(t("confirm_delete_post"))) return;
    const { error } = await supabase().from("posts").delete().eq("id", p.id);
    if (error) return setError(errorMessage(error));
    if (p.image_path) await supabase().storage.from(MEDIA_BUCKET).remove([p.image_path]);
    setPosts((prev) => prev.filter((x) => x.id !== p.id));
  }

  return (
    <div className="flex flex-col gap-4">
      <Composer
        familyId={familyId}
        onPosted={(p) => {
          setPosts((prev) => (prev.some((x) => x.id === p.id) ? prev : [p, ...prev]));
          void signUrls([p]);
        }}
      />
      <ErrorText>{error}</ErrorText>
      {loading ? (
        <Spinner />
      ) : posts.length === 0 ? (
        <p className="py-10 text-center text-muted">{t("no_posts")}</p>
      ) : (
        <>
          {posts.map((p) => (
            <Card key={p.id} className="flex flex-col gap-3">
              <div className="flex items-start justify-between gap-2">
                <div>
                  <p className="font-semibold">{nameOf(p.author_id) ?? t("family_member")}</p>
                  <p className="text-sm text-muted">
                    <time dateTime={p.created_at} title={new Date(p.created_at).toLocaleString()}>
                      {when(p.created_at)}
                    </time>
                  </p>
                </div>
                {(p.author_id === me || isAdmin(currentRole)) && (
                  <Button variant="danger" className="min-h-9 px-2 text-sm" onClick={() => remove(p)}>
                    {t("delete")}
                  </Button>
                )}
              </div>
              {p.body && <p className="whitespace-pre-wrap leading-relaxed">{p.body}</p>}
              {p.image_path &&
                (urls[p.image_path] ? (
                  // eslint-disable-next-line @next/next/no-img-element -- signed URLs, not optimizable
                  <img src={urls[p.image_path]} alt="" className="w-full rounded-xl border border-line" loading="lazy" />
                ) : (
                  <div className="aspect-video w-full animate-pulse rounded-xl bg-accent-soft" />
                ))}
            </Card>
          ))}
          {hasMore && (
            <Button variant="secondary" onClick={loadOlder}>
              {t("older_posts")}
            </Button>
          )}
        </>
      )}
    </div>
  );
}

function Composer({ familyId, onPosted }: { familyId: string; onPosted: (p: Post) => void }) {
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
      const sb = supabase();
      let image_path: string | null = null;
      if (file) {
        const jpeg = await toJpeg(file);
        image_path = `${familyId}/posts/${crypto.randomUUID()}.jpg`;
        const { error } = await sb.storage.from(MEDIA_BUCKET).upload(image_path, jpeg, { contentType: "image/jpeg" });
        if (error) throw error;
      }
      const { data, error } = await sb
        .from("posts")
        .insert({ family_id: familyId, body: body.trim(), image_path })
        .select()
        .single();
      if (error) throw error;
      onPosted(data as Post);
      setBody("");
      setFile(null);
      if (fileInput.current) fileInput.current.value = "";
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Card>
      <form onSubmit={submit} className="flex flex-col gap-3">
        <TextArea
          aria-label={t("write_post")}
          placeholder={t("post_ph")}
          rows={3}
          maxLength={5000}
          value={body}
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
