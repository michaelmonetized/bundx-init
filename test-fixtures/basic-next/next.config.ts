import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  allowedDevOrigins: ["basic-next.localhost", "*.localhost"],
  images: {
    remotePatterns: [],
  },
};

export default nextConfig;
