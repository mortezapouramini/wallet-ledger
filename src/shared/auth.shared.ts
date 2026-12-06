import { Response } from "express";
import jwt, { JwtPayload } from "jsonwebtoken";
import { authConfig } from "../configs/auth.config";
import { AccessToken } from "../modules/users/types";

class TokenService {
  constructor(
    private accessTokenTTL: number = authConfig.accessTokenTtlSeconds,
    private accessTokenSecretKey: string = authConfig.jwtSecret,
  ) {}

  /* AccessToken Signer */
  signAccessToken = (userId: string): AccessToken =>
    jwt.sign({}, this.accessTokenSecretKey, {
      algorithm: "HS256",
      issuer: "wallet-api",
      expiresIn: this.accessTokenTTL,
      audience: "wallet-api",
      subject: userId,
    });

  verifyAccessToken = (accessToken: string) => {
    return jwt.verify(accessToken, this.accessTokenSecretKey, {
      algorithms: ["HS256"],
    });
  };
}

export const setAuthCookie = (res: Response, token: AccessToken) => {
  res.cookie(authConfig.cookieName, token, {
    httpOnly: true,
    sameSite: "lax",
    secure: process.env.NODE_ENV === "production",
    path: "/",
    maxAge: authConfig.accessTokenTtlSeconds * 1000,
  });
};

export const tokenService = new TokenService();
