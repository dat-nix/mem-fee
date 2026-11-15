import './globals.css';
import type { Metadata } from 'next';

export const metadata: Metadata = {
  title: 'NCT Member Fee',
  description: 'Submit and manage NCT semester membership fee payments.',
};

export default function RootLayout({
  children,
}: Readonly<{ children: React.ReactNode }>) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
