export type Token = string;

export interface RefreshTokenCache {
  userId: string;
  familyId: string;
  tokenHash: string;
  expiresAt: Date;
}
