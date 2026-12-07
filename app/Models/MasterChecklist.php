<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Attributes\Fillable;
use Illuminate\Database\Eloquent\Factories\HasFactory;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;
use Illuminate\Database\Eloquent\Relations\HasMany;

#[Fillable(['market_id', 'assigned_joki_id', 'status'])]
class MasterChecklist extends Model
{
    use HasFactory;

    /**
     * Get the market associated with this master checklist.
     *
     * @return BelongsTo<Market, $this>
     */
    public function market(): BelongsTo
    {
        return $this->belongsTo(Market::class);
    }

    /**
     * Get the joki assigned to this master checklist.
     *
     * @return BelongsTo<User, $this>
     */
    public function joki(): BelongsTo
    {
        return $this->belongsTo(User::class, 'assigned_joki_id');
    }

    /**
     * Get the items in this master checklist.
     *
     * @return HasMany<MasterChecklistItem, $this>
     */
    public function items(): HasMany
    {
        return $this->hasMany(MasterChecklistItem::class, 'checklist_id');
    }

    /**
     * Get the orders aggregated under this master checklist.
     *
     * @return HasMany<Order, $this>
     */
    public function orders(): HasMany
    {
        return $this->hasMany(Order::class, 'master_checklist_id');
    }
}
