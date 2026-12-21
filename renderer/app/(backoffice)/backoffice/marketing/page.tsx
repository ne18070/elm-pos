'use client';

import { MarketingTab } from '../components/MarketingTab';
import { PageHeader } from '../components/PageHeader';

export default function MarketingPage() {
  return (
    <div className="p-4 md:p-8 space-y-8">
      <PageHeader title="Marketing & Communication" description="Gérez les notifications globales et les campagnes de fidélisation." />
      <MarketingTab />
    </div>
  );
}
