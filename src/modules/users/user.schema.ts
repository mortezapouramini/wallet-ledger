import z from "zod";

const emailSchema = z.string().trim().toLowerCase().max(255).pipe(z.email());

export const registerUserSchema = z.object({
  name: z.string().trim().min(1).max(100),
  email: emailSchema,
});

export const verifyEmailSchema = z.object({
  token: z.string().regex(/^[A-Za-z0-9_-]{43}$/),
  password: z.string().min(8).max(128),
});

export const pendingUserSchema = z.object({
  name: z.string(),
  email: emailSchema,
});

export const loginUserSchema = z.object({
  email: emailSchema,
  password: z.string().min(1).max(128),
});
