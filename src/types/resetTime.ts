/// Mirrors the Rust-side `format_reset_time` (src-tauri/src/network.rs) so both the popup
/// and the dashboard can re-derive a countdown between polls instead of rendering the
/// static string the backend baked when the last poll succeeded.
export const formatResetIn = (resetsAt: string): string | null => {
  const target = new Date(resetsAt).getTime();
  if (Number.isNaN(target)) return null;
  const seconds = Math.floor((target - Date.now()) / 1000);
  if (seconds <= 0) return "now";
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.floor(seconds / 60) % 60;
  return hours > 0 ? `${hours}h ${minutes}m` : `${minutes}m`;
};
