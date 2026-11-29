"use client";

import type { Session } from "@supabase/supabase-js";
import { createContext, useCallback, useContext, useEffect, useMemo, useState } from "react";
import { supabase } from "@/lib/supabase";
import type { Membership, Profile, Role } from "@/lib/types";

const CURRENT_FAMILY_KEY = "breuer.currentFamilyId";

interface AppState {
  loading: boolean;
  session: Session | null;
  profile: Profile | null;
  memberships: Membership[];
  currentFamilyId: string | null;
  currentRole: Role | undefined;
  setCurrentFamilyId: (id: string) => void;
  refresh: () => Promise<void>;
  signOut: () => Promise<void>;
}

const Ctx = createContext<AppState | null>(null);

export function useApp(): AppState {
  const v = useContext(Ctx);
  if (!v) throw new Error("useApp must be used inside <AppProvider>");
  return v;
}

function readStoredFamily(): string | null {
  try {
    return localStorage.getItem(CURRENT_FAMILY_KEY);
  } catch {
    return null;
  }
}

export function AppProvider({ children }: { children: React.ReactNode }) {
  const [loading, setLoading] = useState(true);
  const [session, setSession] = useState<Session | null>(null);
  const [profile, setProfile] = useState<Profile | null>(null);
  const [memberships, setMemberships] = useState<Membership[]>([]);
  const [currentFamilyId, setCurrent] = useState<string | null>(null);

  const load = useCallback(async (s: Session | null) => {
    if (!s) {
      setProfile(null);
      setMemberships([]);
      setCurrent(null);
      return;
    }
    const sb = supabase();
    const [p, m] = await Promise.all([
      sb.from("profiles").select("id, display_name, avatar_path").eq("id", s.user.id).single(),
      sb
        .from("family_members")
        .select("family_id, role, families(id, name, created_at)")
        .eq("user_id", s.user.id)
        .order("joined_at"),
    ]);
    setProfile((p.data as Profile) ?? null);
    const ms = ((m.data ?? []) as unknown as Membership[]).filter((x) => x.families);
    setMemberships(ms);
    const stored = readStoredFamily();
    setCurrent(ms.find((x) => x.family_id === stored)?.family_id ?? ms[0]?.family_id ?? null);
  }, []);

  useEffect(() => {
    const sb = supabase();
    let active = true;
    sb.auth.getSession().then(async ({ data }) => {
      if (!active) return;
      setSession(data.session);
      await load(data.session);
      setLoading(false);
    });
    const { data: sub } = sb.auth.onAuthStateChange((event, s) => {
      setSession(s);
      if (event === "SIGNED_IN" || event === "SIGNED_OUT" || event === "USER_UPDATED") {
        // Defer: calling Supabase inside this callback can deadlock the auth lock.
        setTimeout(() => void load(s), 0);
      }
    });
    return () => {
      active = false;
      sub.subscription.unsubscribe();
    };
  }, [load]);

  const setCurrentFamilyId = useCallback((id: string) => {
    setCurrent(id);
    try {
      localStorage.setItem(CURRENT_FAMILY_KEY, id);
    } catch {}
  }, []);

  const value = useMemo<AppState>(
    () => ({
      loading,
      session,
      profile,
      memberships,
      currentFamilyId,
      currentRole: memberships.find((m) => m.family_id === currentFamilyId)?.role,
      setCurrentFamilyId,
      refresh: () => load(session),
      signOut: async () => {
        await supabase().auth.signOut();
      },
    }),
    [loading, session, profile, memberships, currentFamilyId, setCurrentFamilyId, load],
  );

  return <Ctx.Provider value={value}>{children}</Ctx.Provider>;
}
