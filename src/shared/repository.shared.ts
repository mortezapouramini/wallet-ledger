import { databasePool } from "../configs/database.config";

export const findUserByEmail = async (email: string): Promise<boolean | null> => {
  const result = await databasePool.query(
    `SELECT EXISTS FROM users WHERE email = $1`,
    [email],
  );
  return result.rows[0] || null;
};