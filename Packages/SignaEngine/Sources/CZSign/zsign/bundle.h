#pragma once
#include "common.h"
#include "json.h"
#include "openssl.h"
#include <vector>
#include <list>
#include <set>

class ZBundle
{
public:
	using CancelCallback = int (*)(void*);
	using ProgressCallback = void (*)(double, void*);
	explicit ZBundle(CancelCallback cancel = nullptr, void* context = nullptr,
					 ProgressCallback progress = nullptr, void* progressContext = nullptr);
	bool CheckCancelled();

public:
	bool SignFolder(ZSignAsset* pSignAsset,
					const string& strFolder,
					const string& strBundleId,
					const string& strBundleVersion,
					const string& strDisplayName,
					const vector<string>& arrDylibFiles,
					const vector<string>& arrRemoveDylibNames,
					bool bForce,
					bool bWeakInject,
					bool bEnableCache,
					bool bRemoveProvision = false);

	bool SignFolder(list<ZSignAsset>* pSignAssets,
					const string& strFolder,
					const string& strBundleId,
					const string& strBundleVersion,
					const string& strDisplayName,
					const vector<string>& arrDylibFiles,
					const vector<string>& arrRemoveDylibNames,
					bool bForce,
					bool bWeakInject,
					bool bEnableCache,
					bool bRemoveProvision = false);

private:
	// Per invocation, never shared across simultaneous or successive jobs.
	bool StopWalking();
	CancelCallback m_cancel;
	void* m_cancelContext;
	bool m_cancelled = false;
	size_t m_walkEntries = 0;

	bool ReportProgress(double fraction);
	bool ReportWork(size_t done, size_t total, double start, double end);
	bool FinishNested();
	double ResourceEnd() const { return m_totalNested ? 0.90 : 0.85; }
	ProgressCallback m_progress;
	void* m_progressContext;
	double m_lastProgress = -1.0;
	size_t m_totalNested = 0;
	size_t m_completedNested = 0;

	bool SignNode(jvalue& jvNode);
	void GetNodeChangedFiles(jvalue& jvNode);
	void GetChangedFiles(jvalue& jvNode, vector<string>& arrChangedFiles);
	bool ModifyPluginsBundleId(const string& strOldBundleId, const string& strNewBundleId);
	bool ModifyBundleInfo(const string& strBundleId, const string& strBundleVersion, const string& strDisplayName);
	bool ChangeAppIcon();

private:
	bool FindAppFolder(const string& strFolder, string& strAppFolder);
	bool GetObjectsToSign(const string& strFolder, jvalue& jvInfo);
	bool GetSignFolderInfo(const string& strFolder, jvalue& jvNode, bool bGetName = false);

private:
	bool GenerateCodeResources(const string& strFolder, jvalue& jvCodeRes);

private:
	bool			m_bForceSign;
	bool			m_bWeakInject;
	bool			m_bRemoveProvision;
	ZSignAsset*		m_pSignAsset;
	list<ZSignAsset>*	m_pSignAssets;
	vector<string>	m_arrInjectDylibs;
	vector<string>	m_arrInjectDylibNames;
	set<string>		m_setRemoveDylibs;

private:
	void ApplyAppModifications();

public:
	bool		m_bEnableDocuments;
	string		m_strMinVersion;
	string		m_strIconFile;
	bool		m_bRemoveExtensions;
	bool		m_bRemoveWatchApp;
	bool		m_bRemoveUISupportedDevices;
	bool		m_bInjectExtensions;
	string			m_strAppFolder;
};
