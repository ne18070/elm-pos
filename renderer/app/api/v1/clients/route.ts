import { NextRequest } from 'next/server';
import { validateApiKey, getApiKey, apiError, handleAuthError, corsHeaders } from '@/lib/api-v1-auth';
import { getSupabaseAdmin as getAdmin } from '@/lib/supabase-admin';
import { normalizePhone } from '@services/supabase/phone';

export const runtime = 'nodejs';

export async function OPTIONS() {
  return new Response(null, { status: 204, headers: corsHeaders() });
}

export async function GET(request: NextRequest) {
  try {
    const { businessId } = await validateApiKey(getApiKey(request), 'read:clients');
    const admin = getAdmin();
    const sp = request.nextUrl.searchParams;
    const page   = Math.max(1, parseInt(sp.get('page')  ?? '1', 10));
    const limit  = Math.min(100, Math.max(1, parseInt(sp.get('limit') ?? '50', 10)));
    const search = sp.get('search') ?? '';

    let query = admin
      .from('clients')
      .select('*', { count: 'exact' })
      .eq('business_id', businessId)
      .order('name')
      .range((page - 1) * limit, page * limit - 1);

    if (search) {
      query = query.or(`name.ilike.%${search}%,phone.ilike.%${search}%,email.ilike.%${search}%`);
    }

    const { data, error, count } = await query;
    if (error) return apiError(error.message, 502);

    return Response.json(
      { data: data ?? [], total: count ?? 0, page, limit },
      { headers: corsHeaders() },
    );
  } catch (err) {
    return handleAuthError(err);
  }
}

export async function POST(request: NextRequest) {
  try {
    const { businessId } = await validateApiKey(getApiKey(request), 'write:clients');
    const admin = getAdmin();

    let body: { name?: string; phone?: string; email?: string; address?: string };
    try {
      body = await request.json();
    } catch {
      return apiError('Invalid JSON body.', 400);
    }

    if (!body.name?.trim()) return apiError('"name" is required.', 400);

    const name    = body.name.trim();
    const phone   = body.phone?.trim() || null;
    const phoneKey = normalizePhone(phone);

    // Upsert par numéro (un numéro = un client, migration 234), quel que soit son format :
    // « 77 123 45 67 » et « +221771234567 » désignent le même client. Pas d'upsert SQL :
    // le trigger trg_clients_phone_guard refuse l'INSERT avant tout ON CONFLICT.
    if (phoneKey) {
      const { data: existing, error: findError } = await admin
        .from('clients')
        .select('id')
        .eq('business_id', businessId)
        .eq('phone_normalized', phoneKey)
        .order('created_at')
        .limit(1)
        .maybeSingle();
      if (findError) return apiError(findError.message, 502);

      if (existing) {
        // Champs absents de la requête : la fiche garde ses valeurs
        const patch: { name: string; email?: string | null; address?: string | null } = { name };
        if (body.email !== undefined) patch.email = body.email?.trim() || null;
        if (body.address !== undefined) patch.address = body.address?.trim() || null;
        const { data, error } = await admin
          .from('clients')
          .update(patch)
          .eq('id', existing.id)
          .select()
          .single();
        if (error) return apiError(error.message, 502);
        return Response.json({ data }, { status: 200, headers: corsHeaders() });
      }
    }

    const { data, error } = await admin
      .from('clients')
      .insert({
        business_id: businessId,
        name,
        phone,
        email: body.email?.trim() || null,
        address: body.address?.trim() || null,
      })
      .select()
      .single();

    if (error) {
      // Même numéro créé entre-temps (autre appel, commande reçue au même moment)
      if (error.hint === 'client_phone_exists') {
        return apiError('A client with this phone number already exists. Retry to update it.', 409);
      }
      return apiError(error.message, 502);
    }

    return Response.json({ data }, { status: 201, headers: corsHeaders() });
  } catch (err) {
    return handleAuthError(err);
  }
}
