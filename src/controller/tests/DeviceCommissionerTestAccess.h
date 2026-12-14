/*
 *
 *    Copyright (c) 2020-2025 Project CHIP Authors
 *    All rights reserved.
 *
 *    Licensed under the Apache License, Version 2.0 (the "License");
 *    you may not use this file except in compliance with the License.
 *    You may obtain a copy of the License at
 *
 *        http://www.apache.org/licenses/LICENSE-2.0
 *
 *    Unless required by applicable law or agreed to in writing, software
 *    distributed under the License is distributed on an "AS IS" BASIS,
 *    WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 *    See the License for the specific language governing permissions and
 *    limitations under the License.
 */
#pragma once

#include <app/DeviceProxy.h>
#include <app/InteractionModelEngine.h>
#include <app/ReadClient.h>
#include <clusters/IcdManagement/Commands.h>
#include <controller/CHIPDeviceController.h>

#include <limits>

namespace chip {

namespace Testing {

class DeviceCommissionerTestAccess
{
public:
    DeviceCommissionerTestAccess() = delete;
    DeviceCommissionerTestAccess(Controller::DeviceCommissioner * commissioner) : mCommissioner(commissioner) {}

    CHIP_ERROR ParseICDInfo(Controller::ReadCommissioningInfo & info) { return mCommissioner->ParseICDInfo(info); }

    void SetAttributeCache(Platform::UniquePtr<app::ClusterStateCache> cache) { mCommissioner->mAttributeCache = std::move(cache); }

#if CHIP_CONFIG_ENABLE_READ_CLIENT
    // Puts a read in flight as SendCommissioningReadRequest does, without sending it, and returns it.
    app::ReadClient * StartReadClient(Messaging::ExchangeManager * exchangeManager)
    {
        mCommissioner->mReadClient = Platform::MakeUnique<app::ReadClient>(
            app::InteractionModelEngine::GetInstance(), exchangeManager, *mCommissioner, app::ReadClient::InteractionType::Read);
        return mCommissioner->mReadClient.get();
    }

    // Marks the read in flight as the last one of kReadCommissioningInfo.
    void SetNoFurtherCommissioningInfoToRead()
    {
        mCommissioner->mReadCommissioningInfoProgress =
            std::numeric_limits<decltype(mCommissioner->mReadCommissioningInfoProgress)>::max();
    }
#endif // CHIP_CONFIG_ENABLE_READ_CLIENT

    void SetCommissioningStage(Controller::CommissioningStage stage) { mCommissioner->mCommissioningStage = stage; }

    void SetDeviceBeingCommissioned(DeviceProxy * device) { mCommissioner->mDeviceBeingCommissioned = device; }

    static void OnICDManagementRegisterClientResponse(
        Controller::DeviceCommissioner * commissioner,
        const app::Clusters::IcdManagement::Commands::RegisterClientResponse::DecodableType & data)
    {
        Controller::DeviceCommissioner::OnICDManagementRegisterClientResponse(commissioner, data);
    }

    static void
    OnICDManagementStayActiveResponse(Controller::DeviceCommissioner * commissioner,
                                      const app::Clusters::IcdManagement::Commands::StayActiveResponse::DecodableType & data)
    {
        Controller::DeviceCommissioner::OnICDManagementStayActiveResponse(commissioner, data);
    }

private:
    Controller::DeviceCommissioner * mCommissioner = nullptr;
};

} // namespace Testing
} // namespace chip
