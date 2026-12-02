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
import { setAuthCookie, signAccessToken } from "../../shared/auth.shared";

export const registerUser = async (
  req: Request<{}, {}, RegisterInput>,
  res: Response<SuccessResponse<string>>,
) => {
  await registerUserService(req.body);
  sendSuccess(res, `After acceptation , we've send a verification link to your email`, 202);
};

export const verifyEmail = async (
  req: Request<{}, {}, VerifyEmailInput>,
  res: Response<SuccessResponse<User>>,
) => {
  const newUser = await verifyEmailService(req.body);
  setAuthCookie(res, signAccessToken({ id: newUser.id }));
  sendSuccess(res, newUser, 201);
};

export const loginUser = async (
  req: Request<{}, {}, LoginInput>,
  res: Response<SuccessResponse<User>>,
) => {
  const { user, accessToken } = await loginUserService(req.body);
  setAuthCookie(res, accessToken);
  sendSuccess(res, user, 200);
};
