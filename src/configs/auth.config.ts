const accessTokenSecret = process.env.ACCESS_SECRET;
const refreshTokenSecret = process.env.REFRESH_SECRET;
if (
  !accessTokenSecret ||
  !refreshTokenSecret ||
  accessTokenSecret.length < 32 ||
  refreshTokenSecret.length < 32
) {
  throw new Error("JWT_SECRET must be set and at least 32 characters long");
}

export const authConfig = {
  accessTokenSecret,
  accessTokenTtlSeconds: Number(process.env.ACCESS_EXPIRES_IN_SECONDS) || 15 * 60,
  cookieName: "refresh-token",
  refreshTokenSecret,
  refreshTokenTtlSeconds : Number(process.env.REFRESH_EXPIRES_IN_SECONDS) || 15 * 60
};
