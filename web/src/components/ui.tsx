"use client";

import { useI18n } from "@/lib/i18n/I18nProvider";
import type { ButtonHTMLAttributes, HTMLAttributes, InputHTMLAttributes, ReactNode, TextareaHTMLAttributes } from "react";

type Variant = "primary" | "secondary" | "ghost" | "danger";

const variants: Record<Variant, string> = {
  primary: "bg-accent text-accent-ink hover:opacity-90",
  secondary: "bg-accent-soft text-ink hover:opacity-90",
  ghost: "text-muted hover:text-ink hover:bg-accent-soft",
  danger: "text-danger hover:bg-accent-soft",
};

export function Button({
  variant = "primary",
  className = "",
  ...props
}: ButtonHTMLAttributes<HTMLButtonElement> & { variant?: Variant }) {
  return (
    <button
      {...props}
      className={`inline-flex min-h-11 items-center justify-center gap-2 rounded-xl px-4 font-medium transition disabled:cursor-not-allowed disabled:opacity-50 ${variants[variant]} ${className}`}
    />
  );
}

export function Input({ label, className = "", ...props }: InputHTMLAttributes<HTMLInputElement> & { label?: string }) {
  const input = (
    <input
      {...props}
      className={`min-h-11 w-full rounded-xl border border-line bg-surface px-3 text-ink outline-none placeholder:text-muted focus:border-accent ${className}`}
    />
  );
  return label ? (
    <label className="flex flex-col gap-1.5">
      <span className="text-sm font-medium text-muted">{label}</span>
      {input}
    </label>
  ) : (
    input
  );
}

export function TextArea({ label, ...props }: TextareaHTMLAttributes<HTMLTextAreaElement> & { label?: string }) {
  const ta = (
    <textarea
      {...props}
      className="w-full resize-y rounded-xl border border-line bg-surface px-3 py-2 text-ink outline-none placeholder:text-muted focus:border-accent"
    />
  );
  return label ? (
    <label className="flex flex-col gap-1.5">
      <span className="text-sm font-medium text-muted">{label}</span>
      {ta}
    </label>
  ) : (
    ta
  );
}

export function Card({ children, className = "", ...props }: HTMLAttributes<HTMLDivElement> & { children: ReactNode }) {
  return (
    <div {...props} className={`rounded-2xl border border-line bg-surface p-4 ${className}`}>
      {children}
    </div>
  );
}

export function ErrorText({ children }: { children: ReactNode }) {
  if (!children) return null;
  return (
    <p role="alert" className="text-sm text-danger">
      {children}
    </p>
  );
}

export function RoleBadge({ label }: { label: string }) {
  return (
    <span className="rounded-full bg-accent-soft px-2.5 py-0.5 text-xs font-medium text-ink">{label}</span>
  );
}

export function Spinner() {
  const { t } = useI18n();
  return (
    <div className="flex justify-center p-8 text-muted" role="status" aria-label={t("loading")}>
      <div className="size-6 animate-spin rounded-full border-2 border-line border-t-accent" />
    </div>
  );
}

export function errorMessage(e: unknown): string {
  if (e && typeof e === "object" && "message" in e) return String((e as { message: unknown }).message);
  return "Something went wrong. Please try again.";
}
