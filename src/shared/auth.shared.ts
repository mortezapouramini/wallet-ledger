import { Response } from "express";
import jwt from "jsonwebtoken";
import { authConfig } from "../configs/auth.config";
import type { Token } from "../types/auth.types";
import argon2 from "argon2";
import { cacheRefreshToken } from "./repository.shared";
import crypto from "crypto";

class TokenService {
  constructor(
    private accessTokenTTL: number = authConfig.accessTokenTtlSeconds,
    private accessTokenSecretKey: string = authConfig.accessTokenSecret,
    private refreshTokenTTL: number = authConfig.refreshTokenTtlSeconds,
    private refreshTokenSecretKey: string = authConfig.refreshTokenSecret,
  ) {}

  /* Access */
  signAccessToken = (userId: string): Token =>
    jwt.sign({}, this.accessTokenSecretKey, {
      algorithm: "HS256",
      issuer: "wallet-api",
      expiresIn: this.accessTokenTTL,
      audience: "wallet-api",
      subject: userId,
    });
  verifyAccessToken = (accessToken: Token) => {
    return jwt.verify(accessToken, this.accessTokenSecretKey, {
      algorithms: ["HS256"],
    });
  };

  /* Refresh */
  signRefreshToken = (userId: string): Token =>
    jwt.sign({}, this.refreshTokenSecretKey, {
      algorithm: "HS256",
      issuer: "wallet-api",
      expiresIn: this.refreshTokenTTL,
      audience: "wallet-api",
      subject: userId,
    });
  verifyRefreshToken = (refreshToken: string) => {
    return jwt.verify(refreshToken, this.refreshTokenSecretKey, {
      algorithms: ["HS256"],
    });
  };
  generateRefreshToken = async (userId: string) => {
    const tokenHash = await argon2.hash(this.signRefreshToken(userId));
    const familyId = crypto.randomUUID();
    const cacheData = {
      userId,
      familyId,
      tokenHash,
      expiresAt: new Date(Date.now() + this.refreshTokenTTL * 1000),
    };
    return await cacheRefreshToken(cacheData);
  };
}

export const setAuthCookie = (res: Response, token: Token) => {
  res.cookie(authConfig.cookieName, token, {
    httpOnly: true,
    sameSite: "lax",
    secure: process.env.NODE_ENV === "production",
    path: "/",
    maxAge: authConfig.refreshTokenTtlSeconds * 1000,
  });
};

export const tokenService = new TokenService();
