<?php

namespace App\Services;

use App\Models\Order;
use App\Models\Receipt;
use App\Models\User;
use App\Models\ActivityLog;
use App\Exceptions\UnauthorizedAssignmentException;
use App\Exceptions\SettlementValidationException;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Illuminate\Support\Facades\Log;

class ReceiptUploadService
{
    /**
     * Upload a receipt for an order.
     *
     * @param User $joki
     * @param Order $order
     * @param UploadedFile $file
     * @return Receipt
     *
     * @throws UnauthorizedAssignmentException
     * @throws SettlementValidationException
     */
    public function upload(User $joki, Order $order, UploadedFile $file): Receipt
    {
        // Ownership validation
        if ($order->assigned_joki_id !== $joki->id) {
            throw new UnauthorizedAssignmentException('Anda tidak memiliki wewenang untuk mengunggah nota untuk pesanan ini.');
        }

        // Status validation: Receipt only allowed during SHOPPING or DELIVERING
        if (! in_array($order->status, ['SHOPPING', 'DELIVERING'])) {
            throw new SettlementValidationException('Nota hanya dapat diunggah saat status pesanan SHOPPING atau DELIVERING.');
        }

        // Store file in the folder on the configured filesystem disk
        $disk = env('FILESYSTEM_DISK', 'public');
        $path = $file->store('receipts', $disk);
        $imageUrl = Storage::disk($disk)->url($path);

        $activityLog = null;
        $receipt = DB::transaction(function () use ($order, $imageUrl, $joki, &$activityLog) {
            $receipt = Receipt::create([
                'order_id' => $order->id,
                'image_url' => $imageUrl,
                'uploaded_by' => $joki->id,
            ]);

            $activityLog = ActivityLog::create([
                'user_id' => $joki->id,
                'action' => 'RECEIPT_UPLOADED',
                'metadata' => [
                    'order_id' => $order->id,
                    'order_number' => $order->order_number,
                    'receipt_id' => $receipt->id,
                    'image_url' => $imageUrl,
                ],
            ]);

            // Structured Contextual Log
            Log::info('Receipt uploaded for order.', [
                'order_id' => $order->id,
                'order_number' => $order->order_number,
                'joki_id' => $joki->id,
                'receipt_id' => $receipt->id,
                'image_url' => $imageUrl,
            ]);

            return $receipt;
        });

        if ($activityLog) {
            event(new \App\Events\SettlementUpdated($order->fresh(), [
                'id' => $activityLog->id,
                'action' => $activityLog->action,
                'metadata' => $activityLog->metadata,
                'created_at' => $activityLog->created_at->toIso8601String(),
                'user' => [
                    'id' => $joki->id,
                    'name' => $joki->name,
                    'email' => $joki->email,
                    'phone_number' => $joki->phone_number,
                ],
            ]));
        }

        return $receipt;
    }
}
