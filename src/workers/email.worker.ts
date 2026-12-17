import { Worker } from "bullmq";
import { sendMail } from "../configs/mail.config";
import type { VerifyEmailJobData } from "../types/jobs.types";
import { redisConnection } from "../configs/bullmq.config";
import crypto from "crypto";
import { redis } from "../configs/redis.config";
import { isEmailRegistered } from "../shared/repository.shared";
import { pendingUserKey } from "../shared/verification-token.shared";

const PENDING_TTL_SECONDS = 15 * 60;

const verifyEmailMessage = (link: string) =>
  `Open this link to verify your email and choose a password:\n${link}\n\nIf you did not request this, ignore this email.`;

export const verifyEmailWorker = new Worker<
  VerifyEmailJobData,
  void,
  "verify-email"
>(
  "emails",
  async (job) => {
    const { name, email } = job.data;
    if (await isEmailRegistered(email)) return;

    let token = job.data.verificationToken;
    if (!token || !(await redis.exists(pendingUserKey(token)))) {
      token = crypto.randomBytes(32).toString("base64url");
      const key = pendingUserKey(token);
      // Save the token before making the link usable so retries can find it.
      await job.updateData({ name, email, verificationToken: token });
      await redis
        .multi()
        .hSet(key, { name, email })
        .expire(key, PENDING_TTL_SECONDS)
        .exec();
    }

    const link = `${process.env.APP_URL}/verify-email?token=${token}`;
    await sendMail(email, "Verify your email", verifyEmailMessage(link));
    console.log(`Verify link sent to ${email}`);
  },
  {
    connection: redisConnection,
    concurrency: 5,
  },
);

verifyEmailWorker.on("active", (job) => {
  console.log(`Job ${job.name} is activated`);
});
verifyEmailWorker.on("completed", (job) => {
  console.log(`Job ${job.name} with ID : ${job.id} is completed`);
});
verifyEmailWorker.on("failed", (job, error) => {
  console.error(`Job ${job?.id} failed:`, error);
});
verifyEmailWorker.on("error", (error) => {
  console.error("Email worker error:", error);
});
