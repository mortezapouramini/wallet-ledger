import type { Request, Response } from "express";
import type {
  LoginInput,
  RegisterInput,
  User,
  VerifyEmailInput,
} from "./types";
import {
  loginUserService,
  registerUserService,
  verifyEmailService,
} from "./user.service";
import { SuccessResponse } from "../../types/response.types";
import { sendSuccess } from "../../shared/respond.shared";
import { setAuthCookie, tokenService } from "../../shared/auth.shared";

export const registerUser = async (
  req: Request<{}, {}, RegisterInput>,
  res: Response<SuccessResponse<string>>,
) => {
  await registerUserService(req.body);
  sendSuccess(
    res,
    `After acceptation , we've send a verification link to your email`,
    202,
  );
};

export const verifyEmail = async (
  req: Request<{}, {}, VerifyEmailInput>,
  res: Response<SuccessResponse<User>>,
) => {
  const { user, accessToken, refreshToken } = await verifyEmailService(
    req.body,
  );
  setAuthCookie(res, refreshToken);
  res.setHeader("authorization", `bearer ${accessToken}`);
  sendSuccess(res, user, 201);
};

export const loginUser = async (
  req: Request<{}, {}, LoginInput>,
  res: Response<SuccessResponse<User>>,
) => {
  const { user, accessToken, refreshToken } = await loginUserService(req.body);
  setAuthCookie(res, refreshToken);
  res.setHeader("authorization", accessToken);
  sendSuccess(res, user, 200);
};
