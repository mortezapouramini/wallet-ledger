import { databasePool } from "../configs/database.config";
import { RefreshTokenCache, Token } from "../types/auth.types";

export const isEmailRegistered = async (
  email: string,
): Promise<boolean> => {
  const result = await databasePool.query(
    `SELECT EXISTS (
    SELECT 1
    FROM users
    WHERE email = $1
);`,
    [email],
  );
  return result.rows[0].exists;
};

export const cacheRefreshToken = async (
  data: RefreshTokenCache,
): Promise<string | null> => {
  const result = await databasePool.query(
    `INSERT INTO refresh_tokens (user_id , family_id , token_hash , expires_at)
    VALUES ($1 , $2 , $3 , $4)
    RETURNING token_hash  
    `,
    [data.userId, data.familyId, data.tokenHash, data.expiresAt],
  );
  return result.rows[0] || null;
};
