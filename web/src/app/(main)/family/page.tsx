"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { useApp } from "@/components/AppProvider";
import { Button, Card, ErrorText, Input, RoleBadge, Spinner, errorMessage } from "@/components/ui";
import { supabase } from "@/lib/supabase";
import { isAdmin, type Invite, type Role } from "@/lib/types";
import { useFamilyPeople } from "@/lib/useFamilyPeople";

export default function FamilyPage() {
  const { session, profile, memberships, currentFamilyId, currentRole, refresh, signOut } = useApp();
  const router = useRouter();
  const familyId = currentFamilyId!;
  const me = session!.user.id;
  const family = memberships.find((m) => m.family_id === familyId)?.families;
  const { people, loaded, reload } = useFamilyPeople(familyId);

  const [nameDraft, setName] = useState<string | null>(null);
  const name = nameDraft ?? profile?.display_name ?? "";
  const [savingName, setSavingName] = useState(false);
  const [error, setError] = useState("");

  async function saveName(e: React.FormEvent) {
    e.preventDefault();
    setSavingName(true);
    setError("");
    const { error } = await supabase().from("profiles").update({ display_name: name.trim() }).eq("id", me);
    setSavingName(false);
    if (error) return setError(errorMessage(error));
    await Promise.all([refresh(), reload()]);
    setName(null);
  }

  async function leave() {
    if (!confirm(`Leave ${family?.name}? You'll need a new invite code to rejoin.`)) return;
    const { error } = await supabase().from("family_members").delete().eq("family_id", familyId).eq("user_id", me);
    if (error) return setError(errorMessage(error));
    await refresh();
    router.replace("/");
  }

  return (
    <div className="flex flex-col gap-6">
      <section className="flex flex-col gap-3">
        <h2 className="text-xl font-semibold">Members</h2>
        {!loaded ? (
          <Spinner />
        ) : (
          <Card className="divide-y divide-line p-0">
            {people.map((p) => (
              <div key={p.userId} className="flex min-h-14 items-center justify-between gap-3 px-4 py-2">
                <span className="font-medium">
                  {p.name}
                  {p.userId === me && <span className="text-muted"> (you)</span>}
                </span>
                <RoleBadge role={p.role} />
              </div>
            ))}
          </Card>
        )}
      </section>

      {isAdmin(currentRole) && <InviteSection familyId={familyId} />}

      <section className="flex flex-col gap-3">
        <h2 className="text-lg font-semibold">My profile</h2>
        <Card>
          <form onSubmit={saveName} className="flex items-end gap-2">
            <div className="flex-1">
              <Input label="Display name" value={name} maxLength={80} onChange={(e) => setName(e.target.value)} />
            </div>
            <Button type="submit" variant="secondary" disabled={savingName || !name.trim() || name.trim() === profile?.display_name}>
              Save
            </Button>
          </form>
          <p className="mt-3 text-sm text-muted">Signed in as {session?.user.email}</p>
        </Card>
      </section>

      <ErrorText>{error}</ErrorText>

      <section className="flex flex-wrap gap-2">
        <Link href="/onboarding" className="inline-flex min-h-11 items-center rounded-xl bg-accent-soft px-4 font-medium">
          Join or start another family
        </Link>
        <Button variant="ghost" onClick={() => signOut()}>
          Sign out
        </Button>
        <Button variant="danger" onClick={leave}>
          Leave this family
        </Button>
      </section>
    </div>
  );
}

function InviteSection({ familyId }: { familyId: string }) {
  const [role, setRole] = useState<Role>("adult");
  const [invite, setInvite] = useState<Invite | null>(null);
  const [busy, setBusy] = useState(false);
  const [copied, setCopied] = useState(false);
  const [error, setError] = useState("");

  async function create() {
    setBusy(true);
    setError("");
    setCopied(false);
    const { data, error } = await supabase().rpc("create_invite", { fid: familyId, invite_role: role });
    setBusy(false);
    if (error) setError(errorMessage(error));
    else setInvite(data as Invite);
  }

  const shareText = invite
    ? `Join our family on Breuer! Sign in and enter this code: ${invite.code}`
    : "";

  async function share() {
    if (!invite) return;
    if (navigator.share) {
      try {
        await navigator.share({ text: shareText });
        return;
      } catch {
        /* cancelled — fall back to copy */
      }
    }
    await navigator.clipboard.writeText(invite.code);
    setCopied(true);
  }

  return (
    <section className="flex flex-col gap-3">
      <h2 className="text-lg font-semibold">Invite someone</h2>
      <Card className="flex flex-col gap-3">
        <div className="flex flex-wrap items-center gap-2">
          <span className="text-muted">Invite as</span>
          {(["adult", "child"] as const).map((r) => (
            <Button key={r} variant={role === r ? "primary" : "secondary"} className="min-h-9 capitalize" onClick={() => setRole(r)}>
              {r}
            </Button>
          ))}
          <Button className="ml-auto" onClick={create} disabled={busy}>
            {busy ? "Creating…" : "Create code"}
          </Button>
        </div>
        {invite && (
          <div className="flex flex-col items-center gap-2 rounded-xl bg-accent-soft p-4 text-center">
            <p className="font-mono text-3xl font-semibold tracking-[0.3em]">{invite.code}</p>
            <p className="text-sm text-muted">
              For a {invite.role} · expires {new Date(invite.expires_at).toLocaleDateString("en-US", { month: "long", day: "numeric" })}
            </p>
            <Button variant="secondary" onClick={share}>
              {copied ? "Copied!" : "Share code"}
            </Button>
          </div>
        )}
        <ErrorText>{error}</ErrorText>
      </Card>
    </section>
  );
}
