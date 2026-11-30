import type { Metadata, Viewport } from "next";
import { AppProvider } from "@/components/AppProvider";
import { E2EEProvider } from "@/components/E2EEProvider";
import { I18nProvider } from "@/lib/i18n/I18nProvider";
import "./globals.css";

export const metadata: Metadata = {
  title: "Breuer",
  description: "Our family, in one place.",
  metadataBase: new URL("https://breuer.center"),
};

export const viewport: Viewport = {
  themeColor: [
    { media: "(prefers-color-scheme: light)", color: "#faf7f2" },
    { media: "(prefers-color-scheme: dark)", color: "#171513" },
  ],
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en" dir="ltr" className="h-full antialiased" suppressHydrationWarning>
      <body className="min-h-full font-sans">
        <I18nProvider>
          <AppProvider>
            <E2EEProvider>{children}</E2EEProvider>
          </AppProvider>
        </I18nProvider>
      </body>
    </html>
  );
}
