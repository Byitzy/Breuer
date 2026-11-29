"use client";

import { useRouter } from "next/navigation";
import { useEffect } from "react";
import { useApp } from "@/components/AppProvider";
import { Spinner } from "@/components/ui";

export default function Home() {
  const { loading, session, memberships } = useApp();
  const router = useRouter();
  useEffect(() => {
    if (loading) return;
    if (!session) router.replace("/login");
    else if (memberships.length === 0) router.replace("/onboarding");
    else router.replace("/feed");
  }, [loading, session, memberships, router]);
  return <Spinner />;
}
