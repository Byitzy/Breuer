"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { supabase } from "@/lib/supabase";
import type { Role } from "@/lib/types";

export interface Person {
  userId: string;
  name: string;
  role: Role;
  joinedAt: string;
}

async function fetchPeople(familyId: string): Promise<Person[]> {
  const sb = supabase();
  const { data: members, error } = await sb
    .from("family_members")
    .select("user_id, role, joined_at")
    .eq("family_id", familyId)
    .order("joined_at");
  if (error) throw error;
  const ids = (members ?? []).map((m) => m.user_id as string);
  const { data: profiles } = ids.length
    ? await sb.from("profiles").select("id, display_name").in("id", ids)
    : { data: [] as { id: string; display_name: string }[] };
  const names = new Map((profiles ?? []).map((p) => [p.id as string, p.display_name as string]));
  return (members ?? []).map((m) => ({
    userId: m.user_id,
    role: m.role,
    joinedAt: m.joined_at,
    name: names.get(m.user_id) || "Family member",
  }));
}

/** Members of a family joined with their profile names. */
export function useFamilyPeople(familyId: string | null) {
  const [state, setState] = useState<{ familyId: string; people: Person[] } | null>(null);
  const [version, setVersion] = useState(0);

  useEffect(() => {
    if (!familyId) return;
    let cancelled = false;
    fetchPeople(familyId)
      .then((people) => {
        if (!cancelled) setState({ familyId, people });
      })
      .catch(() => {
        if (!cancelled) setState({ familyId, people: [] });
      });
    return () => {
      cancelled = true;
    };
  }, [familyId, version]);

  const people = useMemo(() => (state?.familyId === familyId ? state.people : []), [state, familyId]);
  const reload = useCallback(async () => setVersion((v) => v + 1), []);
  const nameOf = useCallback(
    (userId: string | null) => people.find((p) => p.userId === userId)?.name ?? "Family member",
    [people],
  );

  return { people, loaded: state?.familyId === familyId, reload, nameOf };
}
