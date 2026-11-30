import { NextResponse } from 'next/server';

// A lightweight liveness/readiness probe for container and orchestrator
// health checks. It intentionally does not touch the database or any external
// service so that a transient dependency outage does not cause the container
// to be restarted.
export const dynamic = 'force-dynamic';

export function GET() {
  return NextResponse.json(
    {
      status: 'ok',
      timestamp: new Date().toISOString(),
    },
    {
      headers: {
        'Cache-Control': 'no-store',
      },
    },
  );
}
