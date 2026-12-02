import { createHash } from "node:crypto";

export function pendingUserKey(token: string): string {
  const hash = createHash("sha256").update(token).digest("hex");
  return `pending:token:${hash}`;
}
