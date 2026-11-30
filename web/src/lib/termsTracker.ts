"use client";

// The family's "good terms" tracker switch (family_settings, written only
// through set_terms_tracker by an admin). Off unless a row says otherwise.

import { useCallback, useEffect, useState } from "react";
import type { TermsStatus } from "@/lib/crypto/formats";
import type { TermsAudience } from "@/lib/crypto/server";
import type { StringKey } from "@/lib/i18n/strings";
import { supabase } from "@/lib/supabase";

export const STATUS_KEY: Record<TermsStatus, StringKey> = {
  great: "status_great",
  fine: "status_fine",
  cool: "status_cool",
  not_talking: "status_not_talking",
  complicated: "status_complicated",
};

export const AUDIENCE_KEY: Record<TermsAudience, StringKey> = {
  self: "audience_self",
  pair: "audience_pair",
  family: "audience_family",
  circle: "audience_circle",
};

export const AUDIENCE_NOTE_KEY: Record<TermsAudience, StringKey> = {
  self: "audience_self_note",
  pair: "audience_pair_note",
  family: "audience_family_note",
  circle: "audience_circle_warning",
};

export async function setTermsTracker(familyId: string, enabled: boolean) {
  const { error } = await supabase().rpc("set_terms_tracker", { fid: familyId, enabled });
  if (error) throw error;
}

export function useTermsTracker(familyId: string) {
  const [state, setState] = useState<{ familyId: string; enabled: boolean } | null>(null);
  const [version, setVersion] = useState(0);

  useEffect(() => {
    let cancelled = false;
    supabase()
      .from("family_settings")
      .select("terms_tracker_enabled")
      .eq("family_id", familyId)
      .maybeSingle()
      .then(({ data }) => {
        if (!cancelled) setState({ familyId, enabled: data?.terms_tracker_enabled === true });
      });
    return () => {
      cancelled = true;
    };
  }, [familyId, version]);

  const reload = useCallback(() => setVersion((v) => v + 1), []);
  const loaded = state?.familyId === familyId;
  return { enabled: loaded && state.enabled, loaded, reload };
}
