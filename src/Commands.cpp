#include "Commands.h"
#include "CMakeSnippet.h"
#include "LibraryCacheSettings.h"
#include "LockFile.h"
#include "Messages.h"
#include "PackageArguments.h"
#include "PackageCache.h"
#include "ProjectSettings.h"
#include "Session.h"
#include "Status.h"

#include <eacp/Core/Utils/Console.h>
#include <eacp/Core/Utils/Environment.h>
#include <eacp/Core/Utils/Files.h>
#include <eacp/Core/Utils/Format.h>
#include <eacp/Core/Utils/StdPath.h>
#include <eacp/Core/Utils/Strings.h>

#include <ResEmbed/ResEmbed.h>

#include <ea_data_structures/Utilities/VectorUtilities.h>

#include "MerkleHash.h"

#include <algorithm>
#include <array>
#include <cstdio>
#include <filesystem>
#include <stdexcept>

namespace lockstep
{
namespace
{
constexpr auto overrideSuffix = std::string_view {"_SOURCE"};
constexpr auto overridePrefixes =
    std::array<std::string_view, 2> {"LOCKSTEP_", "CPM_"};

std::string getOverrideVariableName(std::string_view prefix, const std::string& name)
{
    return std::string {prefix} + name + std::string {overrideSuffix};
}

// An archive has no commit, so its content hash is what names the version.
std::string describeVersion(PackageKind kind,
                            const std::string& commit,
                            const std::string& hash)
{
    if (kind == PackageKind::archive)
        return "content " + hash;

    return commit + " (content " + hash + ")";
}

std::string getPathForLock(const eacp::FilePath& lockPath, const std::string& path)
{
    auto lockDirectory = eacp::toStdPath(lockPath).parent_path();
    auto relative =
        eacp::toStdPath(eacp::FilePath {path}).lexically_relative(lockDirectory);

    if (relative.empty())
        return path;

    return eacp::FilePath {relative}.str();
}

// Only a bootstrap inside the project is recorded, so the lock's bytes never
// depend on where the project or anything outside it sits.
std::string getBootstrapPathForLock(const CommandOptions& options)
{
    auto relative = getPathForLock(options.lock, options.bootstrap.str());

    if (relative.starts_with("..") || eacp::FilePath {relative}.isAbsolute())
        return {};

    return relative;
}

eacp::FilePath makeAbsolute(const eacp::FilePath& base, const std::string& path)
{
    auto asPath = eacp::FilePath {path};

    if (asPath.isAbsolute())
        return asPath;

    return eacp::FilePath {
        (eacp::toStdPath(base) / eacp::toStdPath(asPath)).lexically_normal()};
}

// A lockstep dependency's messages show up in another project's configure, where
// a path relative to the dependency would be read against the wrong directory.
std::string getPathForUser(const CommandOptions& options, const eacp::FilePath& path)
{
    if (options.isLockstepDependency)
        return path.str();

    auto projectDirectory = eacp::toStdPath(options.sourceDirectory);

    if (projectDirectory.empty())
        projectDirectory = std::filesystem::current_path();

    auto relative = eacp::toStdPath(path).lexically_relative(projectDirectory);
    auto isInsideProject = !relative.empty() && *relative.begin() != "..";

    if (!isInsideProject)
        return path.str();

    return eacp::FilePath {relative}.str();
}

std::string getDependencyDirectory(const CommandOptions& options)
{
    if (!options.isLockstepDependency)
        return {};

    return options.sourceDirectory.str();
}

eacp::FilePath getRequestingFile(const CommandOptions& options)
{
    if (eacp::Files::isFile(options.requestedByFile))
        return options.requestedByFile;

    return options.requestedBy / "CMakeLists.txt";
}

RequestLocation getRequestLocation(const CommandOptions& options,
                                   const std::string& name)
{
    auto file = getRequestingFile(options);

    if (!eacp::Files::isFile(file))
        return {getPathForUser(options, options.requestedBy), std::nullopt};

    return {getPathForUser(options, file),
            findPackageRequestLine(eacp::Files::readFile(file), name)};
}

PackageRequest createRequestFromLock(const eacp::FilePath& lockPath,
                                     const LockedPackage& package)
{
    auto request = PackageRequest {
        package.name, package.kind, package.url, package.requestedRef, {}};
    request.submoduleSelection = package.submoduleSelection;

    for (const auto& patch: package.patches)
        request.patches.add(makeAbsolute(lockPath.parentDirectory(), patch));

    return request;
}

LockedPackage resolvePackage(const PackageCache& cache,
                             const PackageRequest& request,
                             const std::vector<std::string>& patchesForLock)
{
    printStatus("resolving " + request.name + " at '" + request.ref + "' from "
                + request.url);
    auto materialized = cache.materialize(request, {}, Network::allowed);
    printStatus(
        "locked " + request.name + " at "
        + describeVersion(request.kind, materialized.commit, materialized.hash));

    return {request.name,
            request.kind,
            request.url,
            request.ref,
            patchesForLock,
            request.submoduleSelection,
            materialized.commit,
            materialized.submodules,
            materialized.usesGitLfs,
            materialized.hash};
}

eacp::FilePath ensureLockedPackageIsCached(const CommandOptions& options,
                                           const PackageCache& cache,
                                           const PackageRequest& request,
                                           const LockedPackage& locked,
                                           Network network)
{
    if (cache.hasIntactEntry(locked.hash, Verification::trustStamp))
        return cache.getSourceDirectory(locked.hash);

    cache.removeEntry(locked.hash);
    printStatus("fetching " + locked.name + " "
                + describeVersion(locked.kind, locked.commit, locked.hash)
                + " into the cache");
    auto materialized = cache.materialize(request, locked.commit, network);

    for (const auto& submodule: materialized.submodules)
    {
        auto isLockedEntry = [&](const LockedSubmodule& entry)
        { return isSameSubmodule(entry, submodule); };

        if (!EA::Vectors::findIf(locked.submodules, isLockedEntry))
        {
            throw std::runtime_error(
                locked.name + "'s submodule " + submodule.path + " is at "
                + submodule.commit + " from " + submodule.url
                + ", which the lock does not record; re-lock it "
                  "with -DLOCKSTEP_MODE=update");
        }
    }

    if (materialized.submodules.size() != locked.submodules.size())
    {
        throw std::runtime_error(locked.name + " checks out "
                                 + std::to_string(materialized.submodules.size())
                                 + " submodules, but the lock records "
                                 + std::to_string(locked.submodules.size()));
    }

    if (materialized.hash != locked.hash)
    {
        throw std::runtime_error(describeChangedContent(
            {locked.name, locked.url, getPathForUser(options, options.lock)}));
    }

    return materialized.sourceDirectory;
}

Network getNetworkForMode(Mode mode)
{
    if (mode == Mode::offline)
        return Network::forbidden;

    return Network::allowed;
}

// CPM's rule: a relative patch is looked for beside the CMake file that names
// it, then under the directory of the CMakeLists.txt being processed.
eacp::FilePath findPatchFile(const CommandOptions& options, const std::string& patch)
{
    if (!options.requestedByFile.empty())
    {
        auto besideFile =
            makeAbsolute(options.requestedByFile.parentDirectory(), patch);

        if (eacp::Files::isFile(besideFile))
            return besideFile;
    }

    return makeAbsolute(options.requestedBy, patch);
}

PackageRequest createRequest(const CommandOptions& options, const PackageSpec& spec)
{
    auto request = PackageRequest {spec.name, spec.kind, spec.url, spec.ref, {}};
    request.submoduleSelection = spec.submoduleSelection;
    request.archiveHash = spec.archiveHash;

    for (const auto& patch: spec.patches)
        request.patches.add(findPatchFile(options, patch));

    return request;
}

PackageCache createPackageCache(const CommandOptions& options)
{
    return PackageCache {options.cache, options.cmake};
}

std::vector<std::string> getPatchesForLock(const CommandOptions& options,
                                           const PackageSpec& spec)
{
    auto patches = std::vector<std::string> {};

    for (const auto& patch: spec.patches)
    {
        auto absolute = findPatchFile(options, patch);
        patches.push_back(getPathForLock(options.lock, absolute.str()));
    }

    return patches;
}

std::string describeRequest(const std::string& url,
                            const std::string& ref,
                            const std::string& otherUrl)
{
    if (url != otherUrl)
        return eacp::Strings::format("from {} at '{}'", url, ref);

    return eacp::Strings::format("at '{}'", ref);
}

bool isSameSourceAsLock(const PackageSpec& spec, const LockedPackage& locked)
{
    return locked.url == spec.url && locked.requestedRef == spec.ref
           && locked.kind == spec.kind;
}

LockMismatch createLockMismatch(const CommandOptions& options,
                                const PackageSpec& spec,
                                const LockedPackage& locked)
{
    return {getRequestLocation(options, spec.name),
            spec.name,
            getPathForUser(options, options.lock),
            describeRequest(spec.url, spec.ref, locked.url),
            describeRequest(locked.url, locked.requestedRef, spec.url),
            getPathForUser(options, options.buildDirectory),
            getDependencyDirectory(options)};
}

std::optional<LockMismatch> findLockMismatch(const CommandOptions& options,
                                             const PackageSpec& spec,
                                             const LockedPackage& locked)
{
    if (!isSameSourceAsLock(spec, locked))
        return createLockMismatch(options, spec, locked);

    if (locked.patches != getPatchesForLock(options, spec))
    {
        auto mismatch = createLockMismatch(options, spec, locked);
        mismatch.requestedDescription = "with other patches";
        mismatch.lockedDescription = "with the patches it records";
        return mismatch;
    }

    if (!isSameSelection(locked.submoduleSelection, spec.submoduleSelection))
    {
        auto mismatch = createLockMismatch(options, spec, locked);
        mismatch.requestedDescription = "with other submodules";
        mismatch.lockedDescription = "with the submodules it records";
        return mismatch;
    }

    return std::nullopt;
}

void checkRequestMatchesLock(const CommandOptions& options,
                             const PackageSpec& spec,
                             const LockedPackage& locked)
{
    if (auto mismatch = findLockMismatch(options, spec, locked))
        throw std::runtime_error(describeLockMismatch(*mismatch));
}

eacp::FilePath resolveLockedSource(const CommandOptions& options,
                                   const PackageSpec& spec,
                                   const Session& session)
{
    auto cache = createPackageCache(options);
    auto lock = readLockFile(options.lock);
    auto request = createRequest(options, spec);

    if (options.mode == Mode::update || session.isWritingNewLock)
    {
        auto resolved =
            resolvePackage(cache, request, getPatchesForLock(options, spec));
        lock.storePackage(resolved);
        lock.bootstrap = getBootstrapPathForLock(options);
        writeLockFile(options.lock, lock);
        return cache.getSourceDirectory(resolved.hash);
    }

    auto locked = lock.findPackage(spec.name);

    if (!locked)
    {
        throw std::runtime_error(describeUnlockedRequest(
            {getRequestLocation(options, spec.name),
             spec.name,
             getPathForUser(options, options.lock),
             eacp::Files::isFile(options.lock),
             getPathForUser(options, options.buildDirectory),
             getDependencyDirectory(options)}));
    }

    checkRequestMatchesLock(options, spec, *locked);
    return ensureLockedPackageIsCached(
        options, cache, request, *locked, getNetworkForMode(options.mode));
}

std::optional<SessionOverride> findOverride(const PackageSpec& spec,
                                            const Session& session)
{
    if (auto overridden = session.findOverride(spec.name))
        return overridden;

    for (auto prefix: overridePrefixes)
    {
        auto variable = getOverrideVariableName(prefix, spec.name);

        if (auto value = eacp::getEnvValue(variable); !value.empty())
            return SessionOverride {spec.name, value, variable};
    }

    return std::nullopt;
}

std::string getCheckoutStamp(const eacp::FilePath& checkout, const std::string& hash)
{
    return hash + " " + computeTreeStamp(checkout);
}

bool isCheckoutCurrent(const eacp::FilePath& stampPath,
                       const eacp::FilePath& checkout,
                       const std::string& hash)
{
    return eacp::Files::isFile(stampPath) && eacp::Files::isDirectory(checkout)
           && eacp::Files::readFile(stampPath) == getCheckoutStamp(checkout, hash);
}

// SOURCE_DIR beside a repository or URL: the locked tree is copied there, and
// copied again whenever the stamp kept in the build directory stops matching.
eacp::FilePath placeCheckout(const CommandOptions& options,
                             const PackageSpec& spec,
                             const eacp::FilePath& cached)
{
    auto checkout =
        makeAbsolute(options.requestedBinaryDirectory, spec.checkoutDirectory);
    auto stampPath =
        options.buildDirectory / "_lockstep" / "checkouts" / (spec.name + ".stamp");
    auto hash = cached.fileName();

    if (isCheckoutCurrent(stampPath, checkout, hash))
        return checkout;

    printStatus("checking out " + spec.name + " into " + checkout.str());
    eacp::Files::removeAll(checkout);

    if (!eacp::Files::copyDirectory(cached, checkout))
        throw std::runtime_error(formatUserError(
            "lockstep could not copy " + spec.name + " into its SOURCE_DIR "
                + checkout.str() + ".",
            "Make " + checkout.str() + " writable, then configure again."));

    eacp::Files::createDirectories(stampPath.parentDirectory());
    eacp::Files::writeFile(stampPath,
                           std::string_view {getCheckoutStamp(checkout, hash)});
    return checkout;
}

eacp::FilePath resolvePackageSource(const CommandOptions& options,
                                    const PackageSpec& spec,
                                    const Session& session)
{
    if (auto overridden = findOverride(spec, session))
    {
        auto setting = overridden->variable + "=" + overridden->sourceDirectory;

        if (options.isCI && options.mode == Mode::locked)
        {
            throw std::runtime_error(
                formatUserError(setting + " overrides " + spec.name
                                    + ", which LOCKSTEP_CI forbids in locked mode.",
                                "Unset " + overridden->variable
                                    + ", or configure without -DLOCKSTEP_CI=ON."));
        }

        printStatus("WARNING: " + spec.name + " comes from the local override "
                    + setting + ", not from the lock");
        return makeAbsolute(options.sourceDirectory, overridden->sourceDirectory);
    }

    if (spec.kind == PackageKind::local)
        return makeAbsolute(options.requestedBy, spec.localSourceDirectory);

    auto cached = resolveLockedSource(options, spec, session);

    if (spec.checkoutDirectory.empty())
        return cached;

    return placeCheckout(options, spec, cached);
}

std::string getBinaryDirectory(const CommandOptions& options,
                               const std::string& name)
{
    auto lowerName = eacp::Strings::toLower(name);
    return (options.buildDirectory / "_deps" / (lowerName + "-build")).str();
}

std::string createVariable(const std::string& name, const std::string& value)
{
    return "set(" + name + " " + quoteForCMake(value) + ")\n";
}

std::string createPackageVariables(const SessionPackage& package, bool isAdded)
{
    auto snippet = std::string {};
    snippet += createVariable(package.name + "_SOURCE_DIR", package.sourceDirectory);
    snippet += createVariable(package.name + "_BINARY_DIR", package.binaryDirectory);

    if (isAdded)
        snippet += createVariable(package.name + "_ADDED", "YES");
    else
        snippet += createVariable(package.name + "_ADDED", "NO");

    snippet += createVariable("CPM_LAST_PACKAGE_NAME", package.name);
    snippet += createVariable("CPM_PACKAGE_" + package.name + "_SOURCE_DIR",
                              package.sourceDirectory);
    snippet += createVariable("CPM_PACKAGE_" + package.name + "_BINARY_DIR",
                              package.binaryDirectory);
    return snippet;
}

std::string createAddSubdirectory(const PackageSpec& spec,
                                  const SessionPackage& package)
{
    auto subdirectory = eacp::FilePath {package.sourceDirectory};

    if (!spec.sourceSubdirectory.empty())
        subdirectory = subdirectory / spec.sourceSubdirectory;

    if (spec.isDownloadOnly || !eacp::Files::isFile(subdirectory / "CMakeLists.txt"))
        return {};

    auto snippet = std::string {};

    for (const auto& [name, value]: spec.options)
        snippet += createVariable(name, value);

    snippet += "set(CMAKE_POLICY_DEFAULT_CMP0077 NEW)\n";
    snippet += "add_subdirectory(" + quoteForCMake(subdirectory.str()) + " "
               + quoteForCMake(package.binaryDirectory);

    if (spec.isExcludedFromAll)
        snippet += " EXCLUDE_FROM_ALL";

    if (spec.isSystem)
        snippet += " SYSTEM";

    return snippet + ")\n";
}

// What CPM writes after adding a package, so a later find_package(<Name>) in
// config mode finds the package already added instead of an installed one.
std::string createFindPackageRedirect(const PackageSpec& spec)
{
    if (spec.isDownloadOnly)
        return {};

    auto lowerName = eacp::Strings::toLower(spec.name);
    auto redirects =
        std::string {"${CMAKE_FIND_PACKAGE_REDIRECTS_DIR}/"} + lowerName;
    return R"cmake(file(WRITE ")cmake" + redirects
           + R"cmake(-config.cmake" "include(\"\${CMAKE_CURRENT_LIST_DIR}/)cmake"
           + lowerName + R"cmake(-extra.cmake\" OPTIONAL)\n"))cmake" + "\n"
           + R"cmake(file(WRITE ")cmake" + redirects
           + R"cmake(-config-version.cmake" "set(PACKAGE_VERSION_COMPATIBLE TRUE)\n)cmake"
             R"cmake(set(PACKAGE_VERSION_EXACT TRUE)\n"))cmake"
           + "\n";
}

// Every command that includes the snippet is a function, so the package's
// variables are handed on to its caller, as CPM's cpm_export_variables does.
std::string createPropagatingBlock(const std::string& name, const std::string& body)
{
    auto propagated =
        eacp::Vector<std::string> {name + "_SOURCE_DIR",
                                   name + "_BINARY_DIR",
                                   name + "_ADDED",
                                   "CPM_LAST_PACKAGE_NAME",
                                   "CPM_PACKAGE_" + name + "_SOURCE_DIR",
                                   "CPM_PACKAGE_" + name + "_BINARY_DIR"};
    auto snippet = "block(SCOPE_FOR VARIABLES PROPAGATE "
                   + eacp::Strings::join(propagated, " ") + ")\n" + body
                   + "endblock()\n";

    for (const auto& variable: propagated)
    {
        snippet += "set(";
        snippet += variable;
        snippet += R"( "${)";
        snippet += variable;
        snippet += R"(}" PARENT_SCOPE))";
        snippet += '\n';
    }

    return snippet;
}

// The module's _lockstep_use_package_added_elsewhere sets the package's
// variables from the copy CPM or another lockstep dependency added.
std::string reusePackageAddedElsewhere(const CommandOptions& options,
                                       const PackageSpec& spec)
{
    printStatus("WARNING: " + options.requestedBy.str() + " asks for " + spec.name
                + ", which this build already added outside "
                + options.sourceDirectory.str() + "; that copy is used, not the one "
                + options.lock.str() + " pins");

    return createPropagatingBlock(
        spec.name, "_lockstep_use_package_added_elsewhere(" + spec.name + ")\n");
}

// What a CPM call outside the lockstep dependency needs to reuse this package
// instead of adding a second copy.
std::string createDependencyPackageRecord(const CommandOptions& options,
                                          const SessionPackage& package)
{
    auto property = "LOCKSTEP_DEPENDENCY_PACKAGE_" + package.name;
    return "set_property(GLOBAL APPEND PROPERTY LOCKSTEP_DEPENDENCY_PACKAGES "
           + package.name + ")\n" + "set_property(GLOBAL PROPERTY " + property
           + "_REF " + quoteForCMake(package.requestedRef) + ")\n"
           + "set_property(GLOBAL PROPERTY " + property + "_SOURCE_DIR "
           + quoteForCMake(package.sourceDirectory) + ")\n"
           + "set_property(GLOBAL PROPERTY " + property + "_BINARY_DIR "
           + quoteForCMake(package.binaryDirectory) + ")\n"
           + "set_property(GLOBAL PROPERTY " + property + "_PROJECT "
           + quoteForCMake(options.sourceDirectory.str()) + ")\n";
}

std::string addPackage(const CommandOptions& options, const PackageSpec& spec)
{
    auto session = readSession(options.buildDirectory);

    if (auto added = session.findPackage(spec.name))
    {
        if (added->requestedRef != spec.ref)
        {
            printStatus("WARNING: " + options.requestedBy.str() + " asks for "
                        + spec.name + " at '" + spec.ref
                        + "', but it was already added at '" + added->requestedRef
                        + "', which is kept");
        }

        return createPropagatingBlock(spec.name,
                                      createPackageVariables(*added, false));
    }

    if (options.packagesAddedElsewhere.contains(spec.name))
        return reusePackageAddedElsewhere(options, spec);

    auto package =
        SessionPackage {spec.name,
                        spec.ref,
                        resolvePackageSource(options, spec, session).str(),
                        getBinaryDirectory(options, spec.name)};
    session.packages.push_back(package);
    writeSession(options.buildDirectory, session);

    auto record = std::string {};

    if (options.isLockstepDependency)
        record = createDependencyPackageRecord(options, package);

    return createPropagatingBlock(spec.name,
                                  createPackageVariables(package, true) + record
                                      + createAddSubdirectory(spec, package)
                                      + createFindPackageRedirect(spec));
}

void writeSnippet(const CommandOptions& options, const std::string& snippet)
{
    eacp::Files::createDirectories(options.output.parentDirectory());
    eacp::Files::writeFile(options.output, std::string_view {snippet});
}

bool isSameFile(const eacp::FilePath& first, const std::string& second)
{
    auto error = std::error_code {};
    return std::filesystem::equivalent(
        eacp::toStdPath(first), eacp::toStdPath(eacp::FilePath {second}), error);
}

void checkLoadedDuringProject(const CommandOptions& options)
{
    auto isBootstrap = [&](const std::string& entry)
    { return isSameFile(options.bootstrap, entry); };
    auto includes = eacp::Strings::split(options.topLevelIncludes, ';');

    if (EA::Vectors::findIf(includes, isBootstrap))
        return;

    throw std::runtime_error(
        options.bootstrap.str()
        + " was include()d, which is too late to route FetchContent_MakeAvailable "
          "through lockstep. Move it before project() in "
        + options.sourceDirectory.str()
        + "/CMakeLists.txt:\n"
          "  include(${CMAKE_CURRENT_LIST_DIR}/<path>/lockstep.cmake)");
}

bool isOverrideVariableWithPrefix(const std::string& variable,
                                  std::string_view prefix)
{
    return variable.size() > prefix.size() + overrideSuffix.size()
           && variable.starts_with(prefix) && variable.ends_with(overrideSuffix);
}

SessionOverride parseOverride(const std::string& definition)
{
    auto equals = definition.find('=');
    auto variable = definition.substr(0, equals);

    for (auto prefix: overridePrefixes)
    {
        if (equals == std::string::npos
            || !isOverrideVariableWithPrefix(variable, prefix))
        {
            continue;
        }

        auto nameLength = variable.size() - prefix.size() - overrideSuffix.size();
        return SessionOverride {variable.substr(prefix.size(), nameLength),
                                definition.substr(equals + 1),
                                variable};
    }

    throw std::runtime_error("--override takes LOCKSTEP_<Name>_SOURCE=<dir> or "
                             "CPM_<Name>_SOURCE=<dir>, not "
                             + definition);
}
} // namespace

namespace
{
// Whether the library cache is on, for the module to include its CMake, and
// a reconfigure when lockstep.json changes. Stops the configure on a
// lockstep.json lockstep cannot read, and, with the cache on, on a setting
// that is not valid.
void writeLibraryCacheSwitch(const CommandOptions& options)
{
    auto settingsFile = getProjectSettingsPath(options.lock);
    auto settings = resolveLibraryCacheSettings(createSettingSources(
        options.cacheVariables, options.settingEnvironment, settingsFile));
    auto isEnabled = isLibraryCacheEnabled(settings);
    auto snippet = std::string {"set(_lockstep_library_cache "}
                   + (isEnabled ? "ON" : "OFF") + ")\n";

    if (isEnabled)
    {
        parseToolchainRanges(settings);
        parseSizeLimits(settings);
    }

    if (eacp::Files::isFile(settingsFile))
        snippet += "set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "
                   + quoteForCMake(settingsFile.str()) + ")\n";

    auto output =
        options.buildDirectory / "_lockstep" / "library-cache-switch.cmake";
    eacp::Files::createDirectories(output.parentDirectory());
    eacp::Files::writeFile(output, snippet);
}

PackageSpec parseArgumentsFrom(const CommandOptions& options)
{
    try
    {
        return parsePackageArguments(options.argumentsAfterSeparator);
    }
    catch (const std::invalid_argument& error)
    {
        throw std::runtime_error(options.requestedBy.str() + ": " + error.what());
    }
}

eacp::Vector<std::string> listLockedPackageNames(const LockFile& lock)
{
    auto lockedNames = eacp::Vector<std::string> {};

    for (const auto& package: lock.packages)
        lockedNames.add(package.name);

    return lockedNames;
}

void checkUpdateNamesAreLocked(const CommandOptions& options, const LockFile& lock)
{
    for (const auto& name: options.names)
    {
        if (!lock.findPackage(name))
        {
            throw std::runtime_error(
                describeUnknownUpdateName({name,
                                           getPathForUser(options, options.lock),
                                           listLockedPackageNames(lock)}));
        }
    }
}

bool isPackageChosenForUpdate(const CommandOptions& options,
                              const LockedPackage& package)
{
    return options.names.empty() || options.names.contains(package.name);
}
} // namespace

// A lockstep dependency is loaded by include() in its own directory, has no
// library cache, and never writes its lock.
int runDependencyBeginCommand(const CommandOptions& options)
{
    if (options.mode == Mode::update)
    {
        throw std::runtime_error(formatUserError(
            options.sourceDirectory.str()
                + " is a lockstep project added as a dependency, which "
                  "LOCKSTEP_MODE=update cannot rewrite.",
            "Configure it on its own with -DLOCKSTEP_MODE=update instead."));
    }

    writeSession(options.buildDirectory, Session {});
    return 0;
}

int runBeginCommand(const CommandOptions& options)
{
    if (options.isLockstepDependency)
        return runDependencyBeginCommand(options);

    checkLoadedDuringProject(options);
    writeLibraryCacheSwitch(options);

    if (options.mode != Mode::update && !isLockFileCurrent(options.lock))
    {
        printStatus(formatUserError(
            options.lock.str()
                + " is not in the form this lockstep writes: it is from another "
                  "version or was edited by hand. Rewrite it with:",
            "cmake -B <build> -DLOCKSTEP_MODE=update"));
    }

    auto session = Session {};
    session.isWritingNewLock =
        options.mode == Mode::locked && !eacp::Files::exists(options.lock);

    for (const auto& definition: options.overrides)
    {
        auto entry = parseOverride(definition);

        if (!entry.sourceDirectory.empty())
            session.overrides.push_back(entry);
    }

    std::stable_partition(
        session.overrides.begin(),
        session.overrides.end(),
        [](const auto& entry)
        { return entry.variable.starts_with(overridePrefixes[0]); });

    writeSession(options.buildDirectory, session);
    return 0;
}

int runAddCommand(const CommandOptions& options)
{
    auto spec = parseArgumentsFrom(options);
    writeSnippet(options, addPackage(options, spec));
    return 0;
}

int runProvideCommand(const CommandOptions& options)
{
    auto spec = parseArgumentsFrom(options);

    if (spec.kind == PackageKind::local)
    {
        writeSnippet(options, {});
        return 0;
    }

    auto snippet = addPackage(options, spec);
    snippet += "FetchContent_SetPopulated(" + spec.name + " SOURCE_DIR \"${"
               + spec.name + "_SOURCE_DIR}\" BINARY_DIR \"${" + spec.name
               + "_BINARY_DIR}\")\n";
    writeSnippet(options, snippet);
    return 0;
}

int runUpdateCommand(const CommandOptions& options)
{
    auto cache = createPackageCache(options);
    auto lock = readLockFile(options.lock);
    auto updatedCount = 0;

    checkUpdateNamesAreLocked(options, lock);

    for (const auto& package: lock.packages)
    {
        if (!isPackageChosenForUpdate(options, package))
            continue;

        auto request = createRequestFromLock(options.lock, package);
        lock.storePackage(resolvePackage(cache, request, package.patches));
        ++updatedCount;
    }

    writeLockFile(options.lock, lock);
    printStatus("updated " + std::to_string(updatedCount) + " package(s); root "
                + readLockFile(options.lock).root);
    return 0;
}

int runVerifyCommand(const CommandOptions& options)
{
    auto cache = createPackageCache(options);
    auto lock = readLockFile(options.lock);
    auto failedCount = 0;

    for (const auto& package: lock.packages)
    {
        auto verification =
            options.isFullVerify ? Verification::rehash : Verification::trustStamp;

        if (cache.hasIntactEntry(package.hash, verification))
        {
            printStatus("ok " + package.name + " " + package.hash);
            continue;
        }

        printStatus(
            "FAILED " + package.name + ": "
            + describeDamagedCacheEntry(
                {package.name, cache.getSourceDirectory(package.hash).str()}));
        ++failedCount;
    }

    if (!isLockFileCurrent(options.lock))
    {
        printStatus(formatUserError(options.lock.str()
                                        + " is not in the form this lockstep "
                                          "writes. Rewrite it with:",
                                    "lockstep update"));
        ++failedCount;
    }

    if (lock.root != lock.computeRootHash())
    {
        printStatus(formatUserError("the root hash in " + options.lock.str()
                                        + " does not match its packages, so it was "
                                          "edited by hand. Rewrite it with:",
                                    "lockstep update"));
        ++failedCount;
    }

    if (failedCount > 0)
        return 1;

    return 0;
}

int runRootCommand(const CommandOptions& options)
{
    if (!options.shouldAnnounce)
    {
        eacp::Console::print(readLockFile(options.lock).computeRootHash());
        return 0;
    }

    if (!eacp::Files::isFile(options.lock))
        return 0;

    auto lock = readLockFile(options.lock);

    if (readSession(options.buildDirectory).isWritingNewLock)
    {
        eacp::Console::print("-- lockstep: no lockstep.lock, so wrote one with "
                             + std::to_string(lock.packages.size())
                             + " packages; commit it.");
    }

    if (options.isLockstepDependency)
    {
        eacp::Console::print("-- lockstep: root " + lock.computeRootHash() + " of "
                             + options.lock.str());
        return 0;
    }

    eacp::Console::print("-- lockstep: root " + lock.computeRootHash());

    return 0;
}

namespace
{
// Written beside the module, which includes them.
constexpr auto moduleCompanionFiles = std::array<std::string_view, 2> {
    "lockstep-library-cache.cmake", "lockstep-dependency.cmake"};

void writeEmbeddedFile(const std::string& name, const eacp::FilePath& output)
{
    auto file = ResEmbed::get(name, "LockstepModule");

    if (!file)
        throw std::runtime_error("this lockstep was built without its CMake module");

    eacp::Files::writeFile(output, file.toStringView());
}
} // namespace

int runCMakeModuleCommand(const CommandOptions& options)
{
    eacp::Files::createDirectories(options.output.parentDirectory());
    writeEmbeddedFile("lockstep-module.cmake", options.output);

    for (auto name: moduleCompanionFiles)
        writeEmbeddedFile(std::string {name}, options.output.sibling(std::string {name}));

    return 0;
}

int runDocsCommand(const CommandOptions&)
{
    auto agentDocs = ResEmbed::get("AgentDocs.md", "AgentDocs");
    std::fwrite(agentDocs.data(), 1, agentDocs.size(), stdout);
    return 0;
}
} // namespace lockstep
