import type {
  LoginInput,
  NewUserRecord,
  RegisterInput,
  User,
  UserWithToken,
  VerifyEmailInput,
} from "./types";
import argon2 from "argon2";
import { createUser, findUserWithPasswordByEmail } from "./user.repository";
import { appError } from "../../middlewares/errorHandler.middleware";
import { redis } from "../../configs/redis.config";
import crypto from "crypto";
import { pendingUserSchema } from "./user.schema";
import { emailQueue } from "../../queues/email.queue";
import { tokenService } from "../../shared/auth.shared";
import { pendingUserKey } from "../../shared/verification-token.shared";

const SEND_LIMIT_WINDOW_SECONDS = 60 * 60;
const MAX_SENDS_PER_WINDOW = 5;

const sendCountKey = (email: string) => `pending:sends:${email}`;

export const registerUserService = async (
  userData: RegisterInput,
): Promise<void> => {
  const [, sends] = await redis
    .multi()
    .set(sendCountKey(userData.email), "0", {
      condition: "NX",
      expiration: { type: "EX", value: SEND_LIMIT_WINDOW_SECONDS },
    })
    .incr(sendCountKey(userData.email))
    .exec();
  if (Number(sends) > MAX_SENDS_PER_WINDOW) {
    throw appError(
      "Too many verification emails requested. Try again later",
      429,
    );
  }

  try {
    await emailQueue.add("verify-email", userData);
  } catch (error) {
    throw error;
  }
};

export const verifyEmailService = async (
  input: VerifyEmailInput,
): Promise<UserWithToken> => {
  const key = pendingUserKey(input.token);
  const data = await redis.hGetAll(key);
  const parsed = pendingUserSchema.safeParse(data);
  if (!parsed.success) {
    throw appError("Invalid or expired link", 400);
  }
  const pendingUser = parsed.data;
  const passwordHash = await argon2.hash(input.password);

  const newUserData: NewUserRecord = {
    name: pendingUser.name,
    email: pendingUser.email,
    passwordHash,
  };
  const user = await createUser(newUserData);
  const accessToken = tokenService.signAccessToken(user.id);
  const refreshToken = tokenService.signRefreshToken(user.id);
  await redis.del(key).catch((error) => {
    console.error("Failed to delete email verification token:", error);
  });
  return { user, accessToken, refreshToken };
};

const dummyHash = argon2.hash(crypto.randomBytes(16).toString("hex"));
export const loginUserService = async (
  userData: LoginInput,
): Promise<UserWithToken> => {
  const row = await findUserWithPasswordByEmail(userData.email);
  if (!row) {
    await argon2.verify(await dummyHash, userData.password);
    throw appError("Invalid email or password", 401);
  }
  const { passwordHash, ...user } = row;

  const isValidPassword = await argon2.verify(passwordHash, userData.password);
  if (!isValidPassword) throw appError("Invalid email or password", 401);
  const accessToken = tokenService.signAccessToken(user.id);
  const refreshToken = tokenService.signRefreshToken(user.id);

  return { user, accessToken, refreshToken };
};
