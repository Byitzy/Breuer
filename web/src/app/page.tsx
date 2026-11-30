"use client";

import { useRouter } from "next/navigation";
import { useEffect } from "react";
import { useApp } from "@/components/AppProvider";
import { useE2EE } from "@/components/E2EEProvider";
import { Spinner } from "@/components/ui";

export default function Home() {
  const { loading, session, memberships } = useApp();
  const { status } = useE2EE();
  const router = useRouter();
  useEffect(() => {
    if (loading) return;
    if (!session) router.replace("/login");
    else if (memberships.length === 0) router.replace("/onboarding");
    else if (status === "new" || status === "untrusted") router.replace("/setup");
    else if (status === "ready" || status === "error") router.replace("/feed");
  }, [loading, session, memberships, status, router]);
  return <Spinner />;
}
