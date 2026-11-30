"use client";

import { createContext, useContext, useEffect, useMemo, useState } from "react";
import { useApp } from "@/components/AppProvider";
import type { E2EE, SetupStatus } from "@/lib/crypto/e2ee";

export type E2EEStatus = "off" | "loading" | "error" | SetupStatus;

interface E2EEState {
  e2ee: E2EE | null;
  status: E2EEStatus;
  /** changes whenever the client reports new state (posts, setup, groups) */
  tick: number;
}

const Ctx = createContext<E2EEState>({ e2ee: null, status: "off", tick: 0 });

export function useE2EE(): E2EEState {
  return useContext(Ctx);
}

/** One encryption client per signed-in user, created lazily in the browser. */
export function E2EEProvider({ children }: { children: React.ReactNode }) {
  const { session, memberships } = useApp();
  const userId = session?.user.id ?? null;
  const [inst, setInst] = useState<{ userId: string; e2ee: E2EE } | null>(null);
  const [failed, setFailed] = useState<string | null>(null);
  const [tick, setTick] = useState(0);

  useEffect(() => {
    if (!userId) return;
    let cancelled = false;
    let created: E2EE | null = null;
    import("@/lib/crypto/client")
      .then((m) => m.openBrowserE2EE(userId))
      .then((e) => {
        if (cancelled) {
          e.stop();
          return;
        }
        created = e;
        setInst({ userId, e2ee: e });
      })
      .catch(() => {
        if (!cancelled) setFailed(userId);
      });
    return () => {
      cancelled = true;
      created?.stop();
    };
  }, [userId]);

  const e2ee = inst && inst.userId === userId ? inst.e2ee : null;

  useEffect(() => {
    if (!e2ee) return;
    return e2ee.onChange(() => setTick((t) => t + 1));
  }, [e2ee]);

  const familyKey = memberships.map((m) => m.family_id).join(",");
  useEffect(() => {
    if (!e2ee) return;
    e2ee.watch(familyKey ? familyKey.split(",") : []);
  }, [e2ee, familyKey]);

  const status: E2EEStatus = !userId ? "off" : failed === userId ? "error" : !e2ee ? "loading" : e2ee.status;
  const value = useMemo(() => ({ e2ee, status, tick }), [e2ee, status, tick]);
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>;
}
